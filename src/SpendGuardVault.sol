// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "./interfaces/IERC20.sol";

/// @title SpendGuardVault — a least-privilege payment vault for autonomous agents
/// @notice A principal deposits a stablecoin (tUSD8 on the QDay Aevum testnet) and
///         authorises a *session key* — a separate, low-privilege agent address —
///         to spend from the vault under a narrow on-chain policy:
///
///           - a per-transaction cap,
///           - a daily cap (UTC day window, enforced on-chain),
///           - an expiry timestamp (the key dies on its own),
///           - a per-key payee allowlist,
///
///         The principal can revoke the key instantly, rotate it, or withdraw the
///         funds at any time. The principal's own key never touches the agent
///         process: if the session key leaks, the worst case is bounded by the
///         caps, the allowlist, and the remaining time to expiry.
///
///         Every state change emits an event, so the full audit trail — deposits,
///         policy grants, payments, revocations — is reconstructible from the
///         explorer alone. Policy violations revert with typed errors; a reverted
///         payment transaction is itself mined and visible on-chain, acting as a
///         permanent, timestamped rejection receipt.
///
/// @dev    Policies are keyed by session-key address, so a principal can run
///         several agents with independent caps from one vault. An optional
///         ERC-8004 identity registry address + per-policy agent id let a policy
///         be bound to the agent's on-chain identity primitive.
contract SpendGuardVault {
    // ─────────────────────────────────────────────────────────────────────────
    // Types
    // ─────────────────────────────────────────────────────────────────────────

    struct Policy {
        uint256 perTxCap; // max amount per single payment (token base units)
        uint256 dailyCap; // max amount per UTC day (token base units)
        uint64 expiry; // unix timestamp; payments valid while block.timestamp < expiry
        uint256 agentId; // ERC-8004 identity id of the agent (0 = unregistered)
        bool active; // a policy exists for this session key
        bool revoked; // principal revoked this key (instant kill-switch)
        uint256 spentToday; // amount spent in the current day window
        uint256 currentDay; // day index (block.timestamp / 1 days) of spentToday
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Errors (typed rejection reasons — decoded by the agent runner and
    // visible as the revert reason of the failed on-chain transaction)
    // ─────────────────────────────────────────────────────────────────────────

    error NotPrincipal();
    error ZeroAddress();
    error ZeroAmount();
    error ZeroCap();
    error PolicyNotActive();
    error KeyRevoked();
    error PolicyExpired();
    error PayeeNotAllowed();
    error AbovePerTxCap();
    error AboveDailyCap();
    error InsufficientVaultBalance();
    error TransferFailed();

    // ─────────────────────────────────────────────────────────────────────────
    // Events (the on-chain audit trail)
    // ─────────────────────────────────────────────────────────────────────────

    event Deposited(address indexed principal, uint256 amount);
    event Withdrawn(address indexed principal, uint256 amount);
    event PolicySet(
        address indexed sessionKey, uint256 perTxCap, uint256 dailyCap, uint64 expiry, uint256 agentId
    );
    event PolicyRevoked(address indexed sessionKey);
    event PayeeAdded(address indexed sessionKey, address indexed payee);
    event PayeeRemoved(address indexed sessionKey, address indexed payee);
    event PaymentExecuted(
        address indexed sessionKey, uint256 indexed agentId, address indexed to, uint256 amount, uint256 spentToday
    );
    event IdentityRegistrySet(address indexed registry);

    // ─────────────────────────────────────────────────────────────────────────
    // State
    // ─────────────────────────────────────────────────────────────────────────

    /// @notice The principal (vault owner). The only address that can deposit,
    ///         withdraw, set/revoke policies, and manage allowlists.
    address public immutable principal;

    /// @notice The ERC-20 the vault holds and pays out (tUSD8 on Aevum).
    IERC20 public immutable token;

    /// @notice Optional ERC-8004 identity registry this vault's policies
    ///         reference via `Policy.agentId`. Set by the principal.
    address public identityRegistry;

    /// @notice Spending policy per session key.
    mapping(address => Policy) private _policies;

    /// @notice Payee allowlist per session key: key => payee => allowed.
    mapping(address => mapping(address => bool)) private _payeeAllowed;

    uint256 private _locked = 1;

    // ─────────────────────────────────────────────────────────────────────────
    // Construction / guards
    // ─────────────────────────────────────────────────────────────────────────

    constructor(address token_) {
        if (token_ == address(0)) revert ZeroAddress();
        principal = msg.sender;
        token = IERC20(token_);
    }

    modifier onlyPrincipal() {
        if (msg.sender != principal) revert NotPrincipal();
        _;
    }

    modifier nonReentrant() {
        if (_locked != 1) revert TransferFailed();
        _locked = 2;
        _;
        _locked = 1;
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Principal: funding
    // ─────────────────────────────────────────────────────────────────────────

    /// @notice Deposit tokens into the vault (principal must approve first).
    function deposit(uint256 amount) external onlyPrincipal nonReentrant {
        if (amount == 0) revert ZeroAmount();
        _safeTransferFrom(msg.sender, address(this), amount);
        emit Deposited(msg.sender, amount);
    }

    /// @notice Withdraw tokens back to the principal — user sovereignty is
    ///         never suspended, not even while a session key is active.
    function withdraw(uint256 amount) external onlyPrincipal nonReentrant {
        if (amount == 0) revert ZeroAmount();
        if (amount > token.balanceOf(address(this))) revert InsufficientVaultBalance();
        _safeTransfer(msg.sender, amount);
        emit Withdrawn(msg.sender, amount);
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Principal: policy management
    // ─────────────────────────────────────────────────────────────────────────

    /// @notice Grant (or replace) the spending policy for a session key.
    /// @dev    Replacing a policy resets the daily counter and clears the
    ///         revoked flag — this is also the re-authorisation path after a
    ///         revoke, and the rotation path when used with a fresh key.
    ///         `expiry` may be any timestamp; enforcement happens in `pay`.
    function setPolicy(address sessionKey, uint256 perTxCap, uint256 dailyCap, uint64 expiry, uint256 agentId)
        external
        onlyPrincipal
    {
        if (sessionKey == address(0)) revert ZeroAddress();
        if (perTxCap == 0 || dailyCap == 0) revert ZeroCap();

        Policy storage p = _policies[sessionKey];
        p.perTxCap = perTxCap;
        p.dailyCap = dailyCap;
        p.expiry = expiry;
        p.agentId = agentId;
        p.active = true;
        p.revoked = false;
        p.spentToday = 0;
        p.currentDay = block.timestamp / 1 days;

        emit PolicySet(sessionKey, perTxCap, dailyCap, expiry, agentId);
    }

    /// @notice Instantly revoke a session key. Every later `pay` from it
    ///         reverts with `KeyRevoked`. The policy record stays on-chain
    ///         for auditability; use `setPolicy` to re-authorise.
    function revoke(address sessionKey) external onlyPrincipal {
        Policy storage p = _policies[sessionKey];
        if (!p.active) revert PolicyNotActive();
        if (p.revoked) revert KeyRevoked();
        p.revoked = true;
        emit PolicyRevoked(sessionKey);
    }

    /// @notice Allow a payee for a session key.
    function addPayee(address sessionKey, address payee) external onlyPrincipal {
        if (payee == address(0)) revert ZeroAddress();
        if (!_policies[sessionKey].active) revert PolicyNotActive();
        _payeeAllowed[sessionKey][payee] = true;
        emit PayeeAdded(sessionKey, payee);
    }

    /// @notice Remove a payee from a session key's allowlist.
    function removePayee(address sessionKey, address payee) external onlyPrincipal {
        if (!_policies[sessionKey].active) revert PolicyNotActive();
        _payeeAllowed[sessionKey][payee] = false;
        emit PayeeRemoved(sessionKey, payee);
    }

    /// @notice Point the vault at an ERC-8004 identity registry (optional —
    ///         policies carry the agent id either way).
    function setIdentityRegistry(address registry) external onlyPrincipal {
        identityRegistry = registry;
        emit IdentityRegistrySet(registry);
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Session key: spending
    // ─────────────────────────────────────────────────────────────────────────

    /// @notice Pay `amount` of the vault token to `to`.
    /// @dev    Callable by any address, but only an address holding an active
    ///         policy (i.e. a session key) gets past the first check — the
    ///         policy lookup *is* the authentication. Checks run in a fixed,
    ///         documented order so the revert reason is deterministic:
    ///         amount → active → revoked → expiry → allowlist → per-tx cap →
    ///         daily cap → vault balance. State is updated before the token
    ///         transfer (checks-effects-interactions).
    function pay(address to, uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();

        Policy storage p = _policies[msg.sender];
        if (!p.active) revert PolicyNotActive();
        if (p.revoked) revert KeyRevoked();
        if (block.timestamp >= p.expiry) revert PolicyExpired();
        if (!_payeeAllowed[msg.sender][to]) revert PayeeNotAllowed();
        if (amount > p.perTxCap) revert AbovePerTxCap();

        uint256 today = block.timestamp / 1 days;
        uint256 spent = (p.currentDay == today) ? p.spentToday : 0;
        if (spent + amount > p.dailyCap) revert AboveDailyCap();
        if (amount > token.balanceOf(address(this))) revert InsufficientVaultBalance();

        // Effects before interaction.
        p.currentDay = today;
        p.spentToday = spent + amount;

        _safeTransfer(to, amount);
        emit PaymentExecuted(msg.sender, p.agentId, to, amount, p.spentToday);
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Views
    // ─────────────────────────────────────────────────────────────────────────

    /// @notice Full policy record for a session key.
    function getPolicy(address sessionKey) external view returns (Policy memory) {
        return _policies[sessionKey];
    }

    /// @notice Whether `payee` is on `sessionKey`'s allowlist.
    function isPayeeAllowed(address sessionKey, address payee) external view returns (bool) {
        return _payeeAllowed[sessionKey][payee];
    }

    /// @notice Amount `sessionKey` has already spent in the current UTC day
    ///         window (0 once the window has rolled over).
    function spentTodayOf(address sessionKey) external view returns (uint256) {
        Policy storage p = _policies[sessionKey];
        if (!p.active) return 0;
        return (p.currentDay == block.timestamp / 1 days) ? p.spentToday : 0;
    }

    /// @notice Remaining daily allowance for `sessionKey` right now.
    function remainingTodayOf(address sessionKey) external view returns (uint256) {
        Policy storage p = _policies[sessionKey];
        if (!p.active || p.revoked) return 0;
        uint256 spent = (p.currentDay == block.timestamp / 1 days) ? p.spentToday : 0;
        return p.dailyCap > spent ? p.dailyCap - spent : 0;
    }

    /// @notice Token balance currently held by the vault.
    function balance() external view returns (uint256) {
        return token.balanceOf(address(this));
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Internal: ERC-20 transfers that also tolerate tokens which return no
    // bool (USDT-style) — success is judged by call success + return data.
    // ─────────────────────────────────────────────────────────────────────────

    function _safeTransfer(address to, uint256 amount) internal {
        (bool ok, bytes memory data) =
            address(token).call(abi.encodeWithSelector(IERC20.transfer.selector, to, amount));
        if (!ok || (data.length != 0 && !abi.decode(data, (bool)))) revert TransferFailed();
    }

    function _safeTransferFrom(address from, address to, uint256 amount) internal {
        (bool ok, bytes memory data) =
            address(token).call(abi.encodeWithSelector(IERC20.transferFrom.selector, from, to, amount));
        if (!ok || (data.length != 0 && !abi.decode(data, (bool)))) revert TransferFailed();
    }
}
