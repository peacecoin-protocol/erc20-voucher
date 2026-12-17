// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import { Test } from "forge-std/Test.sol";
import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import { ERC1967Proxy } from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import { UUPSUpgradeable } from "@openzeppelin/contracts/proxy/utils/UUPSUpgradeable.sol";
import { OwnableUpgradeable } from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import { Initializable } from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import { Voucher } from "../src/Voucher.sol";

contract LegacyVoucherMock is UUPSUpgradeable, Initializable, OwnableUpgradeable {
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

    mapping(string => Issuance) public issuances;
    mapping(string => mapping(address => uint256)) public claimCountPerUser;
    mapping(string => mapping(string => bool)) public isCodeUsed;
    mapping(string => uint256) public claimedAmount;
    mapping(address => string[]) public issuanceIdsByErc20Address;

    function initialize() external initializer {
        __Ownable_init(msg.sender);
    }

    function seedIssuance(
        string calldata issuanceId,
        address token,
        uint256 totalAmount,
        uint256 claimAmount,
        uint256 endTime,
        bytes32 merkleRoot
    ) external onlyOwner {
        issuances[issuanceId] = Issuance(
            issuanceId,
            address(0),
            token,
            issuanceId,
            1,
            claimAmount,
            10,
            totalAmount,
            block.timestamp - 1,
            endTime,
            merkleRoot
        );
        issuanceIdsByErc20Address[token].push(issuanceId);
    }

    function _authorizeUpgrade(address) internal override onlyOwner { }
}

contract PermitTokenMock is ERC20 {
    bool public permitReverts;

    constructor() ERC20("Test token", "TEST") { }

    function mint(address account, uint256 amount) external {
        _mint(account, amount);
    }

    function permit(address owner, address spender, uint256 value, uint256, uint8, bytes32, bytes32) external {
        require(!permitReverts, "permit disabled");
        _approve(owner, spender, value);
    }

    function setPermitReverts(bool value) external {
        permitReverts = value;
    }
}

contract FeeOnTransferTokenMock is PermitTokenMock {
    function _update(address from, address to, uint256 value) internal override {
        if (from != address(0) && to != address(0)) {
            uint256 fee = value / 10;
            super._update(from, address(0), fee);
            value -= fee;
        }
        super._update(from, to, value);
    }
}

contract VoucherTest is Test {
    Voucher internal voucher;
    PermitTokenMock internal token;
    address internal issuer = makeAddr("issuer");
    address internal claimant = makeAddr("claimant");

    function setUp() public {
        voucher = new Voucher();
        voucher.initialize();
        token = new PermitTokenMock();
        token.mint(issuer, 1000 ether);
    }

    function testClaimUsesOnlyItsIssuanceReserve() public {
        bytes32 leafA1 = voucher.getCodeLeaf("code-a-1");
        bytes32 leafA2 = voucher.getCodeLeaf("code-a-2");
        bytes32 rootA = _hashPair(leafA1, leafA2);
        _registerWithRoot(token, "issuance-a", rootA, 10 ether, 10 ether);
        _register(token, "issuance-b", "code-b", 100 ether, 100 ether);

        bytes32[] memory proof = new bytes32[](1);
        proof[0] = leafA2;
        _claim(claimant, "issuance-a", "code-a-1", proof);

        assertEq(token.balanceOf(claimant), 10 ether);
        assertEq(voucher.remainingReserve("issuance-a"), 0);
        assertEq(voucher.remainingReserve("issuance-b"), 100 ether);

        proof[0] = leafA1;
        _commit(claimant, "issuance-a", "code-a-2");
        vm.roll(voucher.claimCommitmentBlocks("issuance-a", claimant) + 1);
        assertLt(voucher.claimCommitmentBlocks("issuance-a", claimant), block.number);
        vm.expectRevert("Claim amount exceeds reserve");
        vm.prank(claimant);
        voucher.claim("issuance-a", "code-a-2", proof, _salt());

        assertEq(voucher.remainingReserve("issuance-b"), 100 ether);
        assertEq(token.balanceOf(address(voucher)), 100 ether);
    }

    function testRegisterRecordsActualReceivedAmountAndReserve() public {
        _register(token, "issuance", "code", 100 ether, 25 ether);

        assertEq(voucher.receivedAmount("issuance"), 100 ether);
        assertEq(voucher.remainingReserve("issuance"), 100 ether);
    }

    function testRegisterRejectsClaimAmountAboveReserve() public {
        vm.expectRevert("Claim amount exceeds reserve");
        _register(token, "issuance", "code", 10 ether, 11 ether);
    }

    function testRegisterRejectsUnexpectedReceivedAmount() public {
        FeeOnTransferTokenMock feeToken = new FeeOnTransferTokenMock();
        feeToken.mint(issuer, 100 ether);

        vm.expectRevert("Unexpected received amount");
        _register(feeToken, "issuance", "code", 100 ether, 10 ether);
    }

    function testClaimRequiresPriorCommitmentAndCannotBeFrontRun() public {
        _register(token, "issuance", "code", 10 ether, 10 ether);
        _commit(claimant, "issuance", "code");
        vm.roll(voucher.claimCommitmentBlocks("issuance", claimant) + 1);

        address attacker = makeAddr("attacker");
        vm.expectRevert("Invalid claim commitment");
        vm.prank(attacker);
        voucher.claim("issuance", "code", new bytes32[](0), _salt());

        vm.prank(claimant);
        voucher.claim("issuance", "code", new bytes32[](0), _salt());
        assertEq(token.balanceOf(claimant), 10 ether);
    }

    function testClaimRejectsMerkleInternalNodeAsCode() public {
        bytes32 leaf1 = voucher.getCodeLeaf("code-1");
        bytes32 leaf2 = voucher.getCodeLeaf("code-2");
        bytes32 root = _hashPair(leaf1, leaf2);
        _registerWithRoot(token, "issuance", root, 10 ether, 10 ether);
        string memory internalNodeCode = string(
            leaf1 < leaf2 ? bytes.concat(leaf1, leaf2) : bytes.concat(leaf2, leaf1)
        );
        _commit(claimant, "issuance", internalNodeCode);
        vm.roll(voucher.claimCommitmentBlocks("issuance", claimant) + 1);

        vm.expectRevert("Invalid claim proof!");
        vm.prank(claimant);
        voucher.claim("issuance", internalNodeCode, new bytes32[](0), _salt());
    }

    function testRegisterUsesExistingAllowanceWhenPermitFails() public {
        token.setPermitReverts(true);
        vm.prank(issuer);
        token.approve(address(voucher), 100 ether);

        _register(token, "issuance", "code", 100 ether, 10 ether);
        assertEq(voucher.remainingReserve("issuance"), 100 ether);
    }

    function testOwnerCanWithdrawRemainingReserveAfterEnd() public {
        _register(token, "issuance", "code", 100 ether, 10 ether);
        vm.warp(block.timestamp + 1 days);

        vm.prank(issuer);
        voucher.withdrawRemainingReserve("issuance");

        assertEq(voucher.remainingReserve("issuance"), 0);
        assertEq(voucher.reservedByToken(address(token)), 0);
        assertEq(token.balanceOf(issuer), 1000 ether);
    }

    function testUpgradeMigratesLegacyIssuanceForClaimAndWithdrawal() public {
        LegacyVoucherMock legacyImplementation = new LegacyVoucherMock();
        ERC1967Proxy proxy = new ERC1967Proxy(
            address(legacyImplementation),
            abi.encodeCall(LegacyVoucherMock.initialize, ())
        );
        LegacyVoucherMock legacy = LegacyVoucherMock(address(proxy));
        uint256 endTime = block.timestamp + 1 days;
        legacy.seedIssuance(
            "legacy",
            address(token),
            20 ether,
            10 ether,
            endTime,
            keccak256(abi.encodePacked("legacy-code"))
        );
        token.mint(address(proxy), 20 ether);

        Voucher newImplementation = new Voucher();
        string[] memory ids = new string[](1);
        ids[0] = "legacy";
        uint256[] memory reserves = new uint256[](1);
        reserves[0] = 20 ether;
        address[] memory owners = new address[](1);
        owners[0] = issuer;
        legacy.upgradeToAndCall(
            address(newImplementation),
            abi.encodeCall(Voucher.initializeV2, (ids, reserves, owners))
        );

        Voucher upgraded = Voucher(address(proxy));
        bytes32 salt = _salt();
        bytes32 commitment = upgraded.getClaimCommitment(
            "legacy",
            "legacy-code",
            claimant,
            salt
        );
        vm.prank(claimant);
        upgraded.commitClaim("legacy", commitment);
        vm.roll(upgraded.claimCommitmentBlocks("legacy", claimant) + 1);
        vm.prank(claimant);
        upgraded.claim("legacy", "legacy-code", new bytes32[](0), salt);
        assertEq(token.balanceOf(claimant), 10 ether);

        vm.warp(endTime);
        vm.prank(issuer);
        upgraded.withdrawRemainingReserve("legacy");
        assertEq(token.balanceOf(address(proxy)), 0);
    }

    function _register(
        PermitTokenMock token_,
        string memory issuanceId,
        string memory code,
        uint256 issuedAmount,
        uint256 claimAmount
    )
        internal
    {
        _registerWithRoot(token_, issuanceId, _codeLeaf(code), issuedAmount, claimAmount);
    }

    function _registerWithRoot(
        PermitTokenMock token_,
        string memory issuanceId,
        bytes32 merkleRoot,
        uint256 issuedAmount,
        uint256 claimAmount
    )
        internal
    {
        vm.prank(issuer);
        voucher.registerIssuance(
            issuanceId,
            issuanceId,
            address(token_),
            1,
            claimAmount,
            10,
            issuedAmount,
            block.timestamp - 1,
            block.timestamp + 1 days,
            merkleRoot,
            block.timestamp + 1 days,
            0,
            bytes32(0),
            bytes32(0)
        );
    }

    function _hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(bytes.concat(a, b)) : keccak256(bytes.concat(b, a));
    }

    function _claim(
        address account,
        string memory issuanceId,
        string memory code,
        bytes32[] memory proof
    ) internal {
        _commit(account, issuanceId, code);
        vm.roll(voucher.claimCommitmentBlocks(issuanceId, account) + 1);
        vm.prank(account);
        voucher.claim(issuanceId, code, proof, _salt());
    }

    function _commit(address account, string memory issuanceId, string memory code) internal {
        bytes32 commitment = voucher.getClaimCommitment(issuanceId, code, account, _salt());
        vm.prank(account);
        voucher.commitClaim(issuanceId, commitment);
    }

    function _salt() internal pure returns (bytes32) {
        return keccak256("test salt");
    }

    function _codeLeaf(string memory code) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(code))));
    }
}
