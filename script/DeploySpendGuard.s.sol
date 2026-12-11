// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {SpendGuardVault} from "../src/SpendGuardVault.sol";

/// @notice Primary deployment: SpendGuardVault wired to the REAL tUSD8 on the
///         QDay Aevum testnet (chain 44005).
/// @dev    Env: TOKEN_ADDRESS (optional; defaults to the real tUSD8).
///         Broadcast with:
///           forge script script/DeploySpendGuard.s.sol --rpc-url aevum \
///             --broadcast --private-key $AEVUM_DEPLOYER_PK
///         Then verify on Blockscout:
///           forge verify-contract <VAULT> src/SpendGuardVault.sol:SpendGuardVault \
///             --chain 44005 --verifier blockscout \
///             --verifier-url https://explorer-test.qday.info/api \
///             --constructor-args $(cast abi-encode "constructor(address)" <TOKEN>)
contract DeploySpendGuard is Script {
    address internal constant AEVUM_TUSD8 = 0x456569838f1d43009A91ebA4263147Afd7233483;

    function run() external returns (SpendGuardVault vault) {
        require(block.chainid == 44005, "DeploySpendGuard: Aevum testnet (44005) only");
        address tokenAddr = vm.envOr("TOKEN_ADDRESS", AEVUM_TUSD8);

        vm.startBroadcast();
        vault = new SpendGuardVault(tokenAddr);
        vm.stopBroadcast();

        console.log("SpendGuardVault deployed:", address(vault));
        console.log("Token:", tokenAddr);
        console.log("Principal:", vault.principal());
    }
}
