// SPDX-License-Identifier: MIT
pragma solidity >=0.8.26 <0.9.0;

import { Test } from "forge-std/Test.sol";
import { ERC1967Proxy } from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import { BaseScript } from "../script/Base.s.sol";
import { Voucher } from "../src/Voucher.sol";

contract SignerHarness is BaseScript {
    function check(address from, uint256 chain, address owner) external view returns (address) {
        return validateSigner(from, chain, owner);
    }
}

contract DeployTest is Test {
    SignerHarness internal script;
    address internal signer;

    function setUp() public {
        script = new SignerHarness();
        signer = makeAddr("deployer");
    }

    function testExplicitSignerOwnsProxy() public {
        address deployer = script.check(signer, block.chainid, signer);
        Voucher implementation = new Voucher();
        vm.prank(deployer);
        ERC1967Proxy proxy = new ERC1967Proxy(address(implementation), abi.encodeCall(Voucher.initialize, ()));
        assertEq(Voucher(address(proxy)).owner(), signer);
    }

    function testRejectZeroSigner() public {
        vm.expectRevert("Missing deployment signer");
        script.check(address(0), block.chainid, signer);
    }

    function testRejectTestAccount() public {
        address account = 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266;
        vm.expectRevert("Public test signer");
        script.check(account, block.chainid, account);
    }

    function testRejectWrongChain() public {
        vm.expectRevert("Unexpected chain");
        script.check(signer, block.chainid + 1, signer);
    }

    function testRejectWrongOwner() public {
        vm.expectRevert("Unexpected deployment signer");
        script.check(signer, block.chainid, address(1));
    }
}
