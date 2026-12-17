// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import { Test } from "forge-std/Test.sol";
import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import { Voucher } from "../src/Voucher.sol";

contract PermitTokenMock is ERC20 {
    constructor() ERC20("Test token", "TEST") { }

    function mint(address account, uint256 amount) external {
        _mint(account, amount);
    }

    function permit(address owner, address spender, uint256 value, uint256, uint8, bytes32, bytes32) external {
        _approve(owner, spender, value);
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
        bytes32 leafA1 = keccak256(abi.encodePacked("code-a-1"));
        bytes32 leafA2 = keccak256(abi.encodePacked("code-a-2"));
        bytes32 rootA = _hashPair(leafA1, leafA2);
        _registerWithRoot(token, "issuance-a", rootA, 10 ether, 10 ether);
        _register(token, "issuance-b", "code-b", 100 ether, 100 ether);

        bytes32[] memory proof = new bytes32[](1);
        proof[0] = leafA2;
        vm.prank(claimant);
        voucher.claim("issuance-a", "code-a-1", proof);

        assertEq(token.balanceOf(claimant), 10 ether);
        assertEq(voucher.remainingReserve("issuance-a"), 0);
        assertEq(voucher.remainingReserve("issuance-b"), 100 ether);

        proof[0] = leafA1;
        vm.expectRevert("Claim amount exceeds reserve");
        vm.prank(claimant);
        voucher.claim("issuance-a", "code-a-2", proof);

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

    function _register(
        PermitTokenMock token_,
        string memory issuanceId,
        string memory code,
        uint256 issuedAmount,
        uint256 claimAmount
    )
        internal
    {
        _registerWithRoot(token_, issuanceId, keccak256(abi.encodePacked(code)), issuedAmount, claimAmount);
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
}
