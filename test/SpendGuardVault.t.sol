// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {SpendGuardVault} from "../src/SpendGuardVault.sol";
import {MockERC20} from "../src/mocks/MockERC20.sol";

/// @notice Full behavioural suite for SpendGuardVault: every success path and
///         every policy rejection path is exercised. Amounts are in tUSD8 base
///         units (6 decimals): 1 tUSD8 = 1_000_000.
contract SpendGuardVaultTest is Test {
    MockERC20 internal token;
    SpendGuardVault internal vault;

    address internal principal = address(0x1111);
    address internal agent = address(0xA6E17); // session key #1
    address internal agent2 = address(0xA6E18); // session key #2
    address internal payee = address(0xBEEF);
    address internal payee2 = address(0xCAFE);
    address internal stranger = address(0xBAD);

    uint256 internal constant PER_TX = 50_000_000; // 50 tUSD8
    uint256 internal constant DAILY = 120_000_000; // 120 tUSD8
    uint256 internal constant AGENT_ID = 8004;

    uint64 internal expiry;

    function setUp() public {
        vm.warp(1_700_000_000); // deterministic "now"
        expiry = uint64(block.timestamp + 7 days);

        token = new MockERC20();
        vm.prank(principal);
        vault = new SpendGuardVault(address(token));

        token.mint(principal, 1_000_000_000); // 1,000 tUSD8
        vm.startPrank(principal);
        token.approve(address(vault), type(uint256).max);
        vault.deposit(500_000_000); // 500 tUSD8 in the vault
        vault.setPolicy(agent, PER_TX, DAILY, expiry, AGENT_ID);
        vault.addPayee(agent, payee);
        vault.addPayee(agent, payee2);
        vm.stopPrank();
    }

    // ── helpers ──────────────────────────────────────────────────────────────

    function _payAs(address key, address to, uint256 amount) internal {
        vm.prank(key);
        vault.pay(to, amount);
    }

    // ── funding ──────────────────────────────────────────────────────────────

    function test_Deposit_IncreasesVaultBalance() public {
        vm.startPrank(principal);
        vault.deposit(100_000_000);
        vm.stopPrank();
        assertEq(vault.balance(), 600_000_000);
        assertEq(token.balanceOf(principal), 400_000_000);
    }

    function test_Deposit_ZeroAmountReverts() public {
        vm.prank(principal);
        vm.expectRevert(SpendGuardVault.ZeroAmount.selector);
        vault.deposit(0);
    }

    function test_Deposit_OnlyPrincipal() public {
        vm.prank(stranger);
        vm.expectRevert(SpendGuardVault.NotPrincipal.selector);
        vault.deposit(1);
    }

    function test_Withdraw_ByPrincipal() public {
        vm.prank(principal);
        vault.withdraw(200_000_000);
        assertEq(vault.balance(), 300_000_000);
        assertEq(token.balanceOf(principal), 700_000_000);
    }

    function test_Withdraw_MoreThanBalanceReverts() public {
        vm.prank(principal);
        vm.expectRevert(SpendGuardVault.InsufficientVaultBalance.selector);
        vault.withdraw(500_000_001);
    }

    function test_Withdraw_OnlyPrincipal() public {
        vm.prank(agent);
        vm.expectRevert(SpendGuardVault.NotPrincipal.selector);
        vault.withdraw(1);
    }

    // ── policy management ────────────────────────────────────────────────────

    function test_Policy_StoredFields() public view {
        SpendGuardVault.Policy memory p = vault.getPolicy(agent);
        assertEq(p.perTxCap, PER_TX);
        assertEq(p.dailyCap, DAILY);
        assertEq(p.expiry, expiry);
        assertEq(p.agentId, AGENT_ID);
        assertTrue(p.active);
        assertFalse(p.revoked);
        assertEq(p.spentToday, 0);
    }

    function test_SetPolicy_OnlyPrincipal() public {
        vm.prank(stranger);
        vm.expectRevert(SpendGuardVault.NotPrincipal.selector);
        vault.setPolicy(agent2, PER_TX, DAILY, expiry, 0);
    }

    function test_SetPolicy_ZeroCapReverts() public {
        vm.prank(principal);
        vm.expectRevert(SpendGuardVault.ZeroCap.selector);
        vault.setPolicy(agent2, 0, DAILY, expiry, 0);
    }

    function test_AddPayee_OnlyPrincipal() public {
        vm.prank(stranger);
        vm.expectRevert(SpendGuardVault.NotPrincipal.selector);
        vault.addPayee(agent, stranger);
    }

    function test_AddPayee_WithoutPolicyReverts() public {
        vm.prank(principal);
        vm.expectRevert(SpendGuardVault.PolicyNotActive.selector);
        vault.addPayee(agent2, payee);
    }

    function test_Revoke_OnlyPrincipal() public {
        vm.prank(stranger);
        vm.expectRevert(SpendGuardVault.NotPrincipal.selector);
        vault.revoke(agent);
    }

    function test_Revoke_WithoutPolicyReverts() public {
        vm.prank(principal);
        vm.expectRevert(SpendGuardVault.PolicyNotActive.selector);
        vault.revoke(agent2);
    }

    function test_DoubleRevokeReverts() public {
        vm.startPrank(principal);
        vault.revoke(agent);
        vm.expectRevert(SpendGuardVault.KeyRevoked.selector);
        vault.revoke(agent);
        vm.stopPrank();
    }

    // ── happy-path payments ──────────────────────────────────────────────────

    function test_Pay_WithinCaps_Succeeds() public {
        _payAs(agent, payee, 40_000_000);
        assertEq(token.balanceOf(payee), 40_000_000);
        assertEq(vault.balance(), 460_000_000);
        assertEq(vault.spentTodayOf(agent), 40_000_000);
        assertEq(vault.remainingTodayOf(agent), DAILY - 40_000_000);
    }

    function test_Pay_EmitsPaymentExecuted() public {
        vm.expectEmit(true, true, true, true);
        emit SpendGuardVault.PaymentExecuted(agent, AGENT_ID, payee, 10_000_000, 10_000_000);
        _payAs(agent, payee, 10_000_000);
    }

    function test_Pay_ExactlyPerTxCap_Succeeds() public {
        _payAs(agent, payee, PER_TX);
        assertEq(token.balanceOf(payee), PER_TX);
    }

    function test_Pay_CumulativeExactlyDailyCap_Succeeds() public {
        _payAs(agent, payee, PER_TX); // 50
        _payAs(agent, payee2, PER_TX); // 100
        _payAs(agent, payee, 20_000_000); // 120 = daily cap exactly
        assertEq(vault.spentTodayOf(agent), DAILY);
        assertEq(vault.remainingTodayOf(agent), 0);
    }

    function test_Pay_ToSecondAllowlistedPayee_Succeeds() public {
        _payAs(agent, payee2, 5_000_000);
        assertEq(token.balanceOf(payee2), 5_000_000);
    }

    // ── rejection paths ──────────────────────────────────────────────────────

    function test_Pay_AbovePerTxCap_Reverts() public {
        vm.prank(agent);
        vm.expectRevert(SpendGuardVault.AbovePerTxCap.selector);
        vault.pay(payee, PER_TX + 1);
    }

    function test_Pay_AboveDailyCap_Reverts() public {
        _payAs(agent, payee, PER_TX); // 50
        _payAs(agent, payee, PER_TX); // 100
        vm.prank(agent);
        vm.expectRevert(SpendGuardVault.AboveDailyCap.selector);
        vault.pay(payee, 20_000_001); // would reach 120,000,001
    }

    function test_Pay_AfterExpiry_Reverts() public {
        vm.warp(expiry + 1);
        vm.prank(agent);
        vm.expectRevert(SpendGuardVault.PolicyExpired.selector);
        vault.pay(payee, 1_000_000);
    }

    function test_Pay_ExpiryBoundary() public {
        vm.warp(expiry - 1); // last valid second
        _payAs(agent, payee, 1_000_000);
        vm.warp(expiry); // at expiry the key is dead
        vm.prank(agent);
        vm.expectRevert(SpendGuardVault.PolicyExpired.selector);
        vault.pay(payee, 1_000_000);
    }

    function test_Pay_ToNonAllowlisted_Reverts() public {
        vm.prank(agent);
        vm.expectRevert(SpendGuardVault.PayeeNotAllowed.selector);
        vault.pay(stranger, 1_000_000);
    }

    function test_Pay_AfterPayeeRemoved_Reverts() public {
        vm.prank(principal);
        vault.removePayee(agent, payee);
        assertFalse(vault.isPayeeAllowed(agent, payee));
        vm.prank(agent);
        vm.expectRevert(SpendGuardVault.PayeeNotAllowed.selector);
        vault.pay(payee, 1_000_000);
    }

    function test_Pay_AfterRevoke_Reverts() public {
        vm.prank(principal);
        vault.revoke(agent);
        vm.prank(agent);
        vm.expectRevert(SpendGuardVault.KeyRevoked.selector);
        vault.pay(payee, 1_000_000);
    }

    function test_Pay_FromNonSessionKey_Reverts() public {
        vm.prank(stranger);
        vm.expectRevert(SpendGuardVault.PolicyNotActive.selector);
        vault.pay(payee, 1_000_000);
    }

    function test_Pay_ZeroAmount_Reverts() public {
        vm.prank(agent);
        vm.expectRevert(SpendGuardVault.ZeroAmount.selector);
        vault.pay(payee, 0);
    }

    function test_Pay_ExceedingVaultBalance_Reverts() public {
        // Give a second key caps far above the vault balance.
        vm.startPrank(principal);
        vault.setPolicy(agent2, 10_000_000_000, 10_000_000_000, expiry, 0);
        vault.addPayee(agent2, payee);
        vm.stopPrank();
        vm.prank(agent2);
        vm.expectRevert(SpendGuardVault.InsufficientVaultBalance.selector);
        vault.pay(payee, 500_000_001);
    }

    // ── day-window behaviour ─────────────────────────────────────────────────

    function test_DailyCap_ResetsNextDay() public {
        _payAs(agent, payee, PER_TX);
        _payAs(agent, payee, PER_TX);
        _payAs(agent, payee, 20_000_000); // daily cap reached
        vm.prank(agent);
        vm.expectRevert(SpendGuardVault.AboveDailyCap.selector);
        vault.pay(payee, 1);

        vm.warp(block.timestamp + 1 days); // next UTC day window
        assertEq(vault.spentTodayOf(agent), 0);
        _payAs(agent, payee, PER_TX); // works again
        assertEq(vault.spentTodayOf(agent), PER_TX);
    }

    // ── lifecycle: revoke → re-authorise, rotation, independence ────────────

    function test_RevokeThenReauthorize_WorksAndResetsCounter() public {
        _payAs(agent, payee, PER_TX); // spend 50 first
        vm.startPrank(principal);
        vault.revoke(agent);
        vault.setPolicy(agent, PER_TX, DAILY, expiry, AGENT_ID); // re-authorise
        vm.stopPrank();
        SpendGuardVault.Policy memory p = vault.getPolicy(agent);
        assertFalse(p.revoked);
        assertEq(p.spentToday, 0);
        _payAs(agent, payee, PER_TX); // full daily budget available again
    }

    function test_SessionKeyRotation_OldKeyDiesNewKeyWorks() public {
        address newKey = address(0x3333);
        vm.startPrank(principal);
        vault.revoke(agent);
        vault.setPolicy(newKey, PER_TX, DAILY, expiry, AGENT_ID);
        vault.addPayee(newKey, payee);
        vm.stopPrank();

        vm.prank(agent);
        vm.expectRevert(SpendGuardVault.KeyRevoked.selector);
        vault.pay(payee, 1_000_000);

        _payAs(newKey, payee, 1_000_000);
        assertEq(token.balanceOf(payee), 1_000_000);
    }

    function test_TwoSessionKeys_IndependentCaps() public {
        vm.startPrank(principal);
        vault.setPolicy(agent2, 10_000_000, 15_000_000, expiry, 0);
        vault.addPayee(agent2, payee);
        vm.stopPrank();

        _payAs(agent, payee, PER_TX); // key 1 spends its own budget
        _payAs(agent2, payee, 10_000_000); // key 2 unaffected
        assertEq(vault.spentTodayOf(agent), PER_TX);
        assertEq(vault.spentTodayOf(agent2), 10_000_000);

        vm.prank(agent2);
        vm.expectRevert(SpendGuardVault.AboveDailyCap.selector);
        vault.pay(payee, 5_000_001); // key 2 hits its own daily cap
    }

    function test_PayeeAllowlist_IsPerKey() public {
        vm.startPrank(principal);
        vault.setPolicy(agent2, PER_TX, DAILY, expiry, 0);
        vm.stopPrank();
        // payee is allowlisted for `agent` only, not for agent2.
        vm.prank(agent2);
        vm.expectRevert(SpendGuardVault.PayeeNotAllowed.selector);
        vault.pay(payee, 1_000_000);
    }

    // ── identity registry ────────────────────────────────────────────────────

    function test_SetIdentityRegistry() public {
        address registry = address(0x8004);
        vm.prank(principal);
        vault.setIdentityRegistry(registry);
        assertEq(vault.identityRegistry(), registry);
    }

    function test_SetIdentityRegistry_OnlyPrincipal() public {
        vm.prank(stranger);
        vm.expectRevert(SpendGuardVault.NotPrincipal.selector);
        vault.setIdentityRegistry(address(0x8004));
    }

    // ── fuzz: any in-policy payment succeeds and accounts exactly ───────────

    function testFuzz_PayWithinCaps_AccountsExactly(uint256 amount) public {
        amount = bound(amount, 1, PER_TX);
        _payAs(agent, payee, amount);
        assertEq(token.balanceOf(payee), amount);
        assertEq(vault.spentTodayOf(agent), amount);
    }
}
