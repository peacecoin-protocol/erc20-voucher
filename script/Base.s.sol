// SPDX-License-Identifier: MIT
pragma solidity >=0.8.26 <0.9.0;

import { Script } from "forge-std/Script.sol";

abstract contract BaseScript is Script {
    // Voucher.initialize assigns ownership to the proxy deployer.
    function deploymentSigner() internal view returns (address signer) {
        return validateSigner(vm.envAddress("ETH_FROM"), vm.envUint("VOUCHER_CHAIN_ID"), vm.envAddress("VOUCHER_OWNER"));
    }

    function validateSigner(address signer, uint256 chainId, address expectedOwner) internal view returns (address) {
        require(signer != address(0), "Missing deployment signer");
        require(block.chainid == chainId, "Unexpected chain");
        require(signer == expectedOwner, "Unexpected deployment signer");

        // Never use the default Anvil account or Foundry script sender, even on a fork.
        require(
            signer != 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266 && signer != 0x1804c8AB1F12E6bbf3894d4083f33e07309d1f38,
            "Public test signer"
        );
        return signer;
    }
}
