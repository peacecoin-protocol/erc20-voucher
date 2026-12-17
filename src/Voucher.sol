// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC2612} from "@openzeppelin/contracts/interfaces/IERC2612.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts/proxy/utils/UUPSUpgradeable.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";

import {console} from "forge-std/console.sol";

contract Voucher is UUPSUpgradeable, Initializable, OwnableUpgradeable {
    using MerkleProof for bytes32[];
    using SafeERC20 for IERC20;

    struct Issuance {
        string issuanceId;
        address owner;
        address erc20Address;
        string name;
        uint256 totalCodeCount;
        uint256 claimAmountPerCode;
        uint256 claimFrequency;
        uint256 totalIssuedAmount;
        uint256 startTime;
        uint256 endTime;
        bytes32 merkleRoot;
    }

    // issuance issuanceId => issuance details
    mapping(string issuanceId => Issuance issuance) public issuances;
    // issuance issuanceId => user => claim count
    mapping(string issuanceId => mapping(address user => uint256 claimCount))
        public claimCountPerUser;
    // issuance issuanceId => issue code => used or not
    mapping(string issuanceId => mapping(string issueCode => bool isUsed))
        public isCodeUsed;
    // issuance issuanceId => claimed amount
    mapping(string issuanceId => uint256 claimedAmount) public claimedAmount;

    mapping(address erc20Address => string[] issuanceIds)
        public issuanceIdsByErc20Address;

    // Kept outside Issuance to preserve the existing getter ABI and struct layout.
    mapping(string issuanceId => uint256 amount) public receivedAmount;
    mapping(string issuanceId => uint256 amount) public remainingReserve;
    mapping(address erc20Address => uint256 amount) public reservedByToken;
    mapping(string issuanceId => mapping(address claimant => bytes32 commitment))
        public claimCommitments;
    mapping(string issuanceId => mapping(address claimant => uint256 blockNumber))
        public claimCommitmentBlocks;
    bool public reserveAccountingInitialized;
    mapping(string issuanceId => bool legacy) public legacyIssuance;

    event RegisterIssuance(
        string issuanceId,
        address owner,
        address erc20Address,
        string name,
        uint256 totalCodeCount,
        uint256 claimAmountPerCode,
        uint256 claimFrequency,
        uint256 totalIssuedAmount,
        uint256 startTime,
        uint256 endTime,
        bytes32 merkleRoot
    );

    event Claim(string issuanceId, string code);
    event CommitClaim(string issuanceId, address claimant, bytes32 commitment);
    event WithdrawReserve(string issuanceId, address owner, uint256 amount);
    event WithdrawUnreservedToken(address erc20Address, address recipient, uint256 amount);

    function initialize() public initializer {
        __Ownable_init(msg.sender);
        reserveAccountingInitialized = true;
    }

    function initializeV2(
        string[] calldata issuanceIds,
        uint256[] calldata reserves,
        address[] calldata issuanceOwners
    ) external reinitializer(2) onlyOwner {
        require(!reserveAccountingInitialized, "Reserve accounting initialized");
        require(issuanceIds.length == reserves.length, "Length mismatch");
        require(issuanceIds.length == issuanceOwners.length, "Length mismatch");

        address[] memory tokenAddresses = new address[](issuanceIds.length);
        uint256 tokenCount;
        for (uint256 i; i < issuanceIds.length; i++) {
            Issuance memory issuance = issuances[issuanceIds[i]];
            require(bytes(issuance.issuanceId).length != 0, "Issuance not found!");
            require(receivedAmount[issuanceIds[i]] == 0, "Issuance already migrated");
            require(issuanceOwners[i] != address(0), "Invalid issuance owner");
            uint256 unclaimedAmount = claimedAmount[issuanceIds[i]] >=
                issuance.totalIssuedAmount
                ? 0
                : issuance.totalIssuedAmount - claimedAmount[issuanceIds[i]];
            require(
                reserves[i] <= unclaimedAmount,
                "Reserve exceeds unclaimed amount"
            );

            receivedAmount[issuanceIds[i]] = issuance.totalIssuedAmount;
            remainingReserve[issuanceIds[i]] = reserves[i];
            reservedByToken[issuance.erc20Address] += reserves[i];
            issuances[issuanceIds[i]].owner = issuanceOwners[i];
            legacyIssuance[issuanceIds[i]] = true;

            bool tokenSeen;
            for (uint256 j; j < tokenCount; j++) {
                if (tokenAddresses[j] == issuance.erc20Address) {
                    tokenSeen = true;
                    break;
                }
            }
            if (!tokenSeen) tokenAddresses[tokenCount++] = issuance.erc20Address;
        }

        for (uint256 i; i < tokenCount; i++) {
            require(
                reservedByToken[tokenAddresses[i]] <=
                    IERC20(tokenAddresses[i]).balanceOf(address(this)),
                "Reserves exceed token balance"
            );
        }
        reserveAccountingInitialized = true;
    }

    function registerIssuance(
        string memory issuanceId,
        string memory _name,
        address _erc20Address,
        uint256 _totalCodeCount,
        uint256 _claimAmountPerCode,
        uint256 _claimFrequency,
        uint256 _totalIssuedAmount,
        uint256 _startTime,
        uint256 _endTime,
        bytes32 _merkleRoot,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external {
        require(reserveAccountingInitialized, "Reserve accounting not initialized");
        require(
            _endTime > _startTime,
            "End time should be after than start time!"
        );
        require(
            bytes(issuances[issuanceId].issuanceId).length == 0,
            "Issuance ID already exists!"
        );

        Issuance storage issuance = issuances[issuanceId];
        issuanceIdsByErc20Address[_erc20Address].push(issuanceId);

        issuance.issuanceId = issuanceId;
        issuance.owner = msg.sender;
        issuance.erc20Address = _erc20Address;
        issuance.name = _name;
        issuance.totalCodeCount = _totalCodeCount;
        issuance.claimAmountPerCode = _claimAmountPerCode;
        issuance.claimFrequency = _claimFrequency;
        issuance.totalIssuedAmount = _totalIssuedAmount;
        issuance.startTime = _startTime;
        issuance.endTime = _endTime;
        issuance.merkleRoot = _merkleRoot;

        try
            IERC2612(_erc20Address).permit(
                msg.sender,
                address(this),
                _totalIssuedAmount,
                deadline,
                v,
                r,
                s
            )
        {} catch {}

        require(
            IERC20(_erc20Address).allowance(msg.sender, address(this)) >=
                _totalIssuedAmount,
            "Insufficient allowance"
        );
        IERC20 token = IERC20(_erc20Address);
        uint256 balanceBefore = token.balanceOf(address(this));
        token.safeTransferFrom(msg.sender, address(this), _totalIssuedAmount);
        uint256 balanceAfter = token.balanceOf(address(this));
        require(balanceAfter >= balanceBefore, "Invalid token balance change");

        uint256 actualReceivedAmount = balanceAfter - balanceBefore;
        require(
            actualReceivedAmount == _totalIssuedAmount,
            "Unexpected received amount"
        );
        require(
            _claimAmountPerCode <= actualReceivedAmount,
            "Claim amount exceeds reserve"
        );

        receivedAmount[issuanceId] = actualReceivedAmount;
        remainingReserve[issuanceId] = actualReceivedAmount;
        reservedByToken[_erc20Address] += actualReceivedAmount;

        emit RegisterIssuance(
            issuanceId,
            msg.sender,
            _erc20Address,
            _name,
            _totalCodeCount,
            _claimAmountPerCode,
            _claimFrequency,
            _totalIssuedAmount,
            _startTime,
            _endTime,
            _merkleRoot
        );
    }

    function commitClaim(
        string calldata issuanceId,
        bytes32 commitment
    ) external {
        require(bytes(issuances[issuanceId].issuanceId).length != 0, "Issuance not found!");
        claimCommitments[issuanceId][msg.sender] = commitment;
        claimCommitmentBlocks[issuanceId][msg.sender] = block.number;
        emit CommitClaim(issuanceId, msg.sender, commitment);
    }

    function claim(
        string memory issuanceId,
        string memory code,
        bytes32[] calldata proof,
        bytes32 salt
    ) external {
        require(reserveAccountingInitialized, "Reserve accounting not initialized");
        Issuance memory issuance = issuances[issuanceId];
        require(bytes(issuance.issuanceId).length != 0, "Issuance not found!");

        require(
            issuance.startTime < block.timestamp &&
                block.timestamp < issuance.endTime,
            "Issuance not started or already ended!"
        );
        require(
            claimCountPerUser[issuanceId][msg.sender] < issuance.claimFrequency,
            "Claim reached limitation!"
        );
        bytes32 leaf;
        if (legacyIssuance[issuanceId]) {
            require(bytes(code).length != 64, "Invalid legacy code length");
            leaf = keccak256(abi.encodePacked(code));
        } else {
            leaf = _codeLeaf(code);
        }
        require(proof.verify(issuance.merkleRoot, leaf), "Invalid claim proof!");
        require(
            claimCommitments[issuanceId][msg.sender] ==
                getClaimCommitment(issuanceId, code, msg.sender, salt),
            "Invalid claim commitment"
        );
        require(
            claimCommitmentBlocks[issuanceId][msg.sender] < block.number,
            "Claim commitment too recent"
        );
        require(!isCodeUsed[issuanceId][code], "Code already used!");
        require(
            issuance.claimAmountPerCode <= remainingReserve[issuanceId],
            "Claim amount exceeds reserve"
        );

        claimCountPerUser[issuanceId][msg.sender]++;
        claimedAmount[issuanceId] += issuance.claimAmountPerCode;
        remainingReserve[issuanceId] -= issuance.claimAmountPerCode;
        reservedByToken[issuance.erc20Address] -= issuance.claimAmountPerCode;

        isCodeUsed[issuanceId][code] = true;
        delete claimCommitments[issuanceId][msg.sender];
        delete claimCommitmentBlocks[issuanceId][msg.sender];

        IERC20(issuance.erc20Address).safeTransfer(
            msg.sender,
            issuance.claimAmountPerCode
        );

        emit Claim(issuanceId, code);
    }

    function withdrawRemainingReserve(string calldata issuanceId) external {
        Issuance memory issuance = issuances[issuanceId];
        require(issuance.owner == msg.sender, "Only issuance owner");
        require(block.timestamp >= issuance.endTime, "Issuance not ended");

        uint256 amount = remainingReserve[issuanceId];
        require(amount != 0, "No remaining reserve");
        remainingReserve[issuanceId] = 0;
        reservedByToken[issuance.erc20Address] -= amount;
        IERC20(issuance.erc20Address).safeTransfer(msg.sender, amount);
        emit WithdrawReserve(issuanceId, msg.sender, amount);
    }

    function withdrawUnreservedToken(
        address erc20Address,
        address recipient
    ) external onlyOwner {
        require(reserveAccountingInitialized, "Reserve accounting not initialized");
        require(recipient != address(0), "Invalid recipient");
        IERC20 token = IERC20(erc20Address);
        uint256 balance = token.balanceOf(address(this));
        require(balance > reservedByToken[erc20Address], "No unreserved balance");
        uint256 amount = balance - reservedByToken[erc20Address];
        token.safeTransfer(recipient, amount);
        emit WithdrawUnreservedToken(erc20Address, recipient, amount);
    }

    function getClaimCommitment(
        string memory issuanceId,
        string memory code,
        address claimant,
        bytes32 salt
    ) public pure returns (bytes32) {
        return keccak256(abi.encode(issuanceId, code, claimant, salt));
    }

    function getCodeLeaf(string memory code) public pure returns (bytes32) {
        return _codeLeaf(code);
    }

    function _codeLeaf(string memory code) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(code))));
    }

    function getIssuanceIdsByErc20Address(
        address _erc20Address
    ) external view returns (string[] memory) {
        return issuanceIdsByErc20Address[_erc20Address];
    }

    function getIssuanceByIssuanceId(
        string memory issuanceId
    ) external view returns (Issuance memory) {
        return issuances[issuanceId];
    }

    function _authorizeUpgrade(
        address newImplementation
    ) internal virtual override onlyOwner {}
}
