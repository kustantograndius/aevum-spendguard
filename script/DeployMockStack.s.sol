// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {SpendGuardVault} from "../src/SpendGuardVault.sol";
import {MockERC20} from "../src/mocks/MockERC20.sol";

/// @notice Fallback / local-demo stack: MockERC20 ("Mock tUSD8", mtUSD8) +
///         SpendGuardVault, with 10,000 mtUSD8 minted to the deployer.
/// @dev    Why this exists: on Aevum the real tUSD8 has permissioned minters
///         and no public faucet route, so the end-to-end demo runs against
///         this clearly-labelled mock — deployed on Aevum itself when used
///         there. The vault is token-agnostic; the primary script wires the
///         real tUSD8 with zero code changes.
///         Works on any chain (anvil 31337 for the local demo, Aevum 44005).
contract DeployMockStack is Script {
    uint256 internal constant DEMO_SUPPLY = 10_000_000_000; // 10,000 mtUSD8 (6 dec)

    function run() external returns (MockERC20 token, SpendGuardVault vault) {
        vm.startBroadcast();
        token = new MockERC20();
        vault = new SpendGuardVault(address(token));
        token.mint(msg.sender, DEMO_SUPPLY);
        vm.stopBroadcast();

        console.log("MockERC20 (mtUSD8) deployed:", address(token));
        console.log("SpendGuardVault deployed:", address(vault));
        console.log("Demo supply minted to deployer:", DEMO_SUPPLY);
    }
}
