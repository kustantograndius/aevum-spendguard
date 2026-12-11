// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Test/demo stand-in for tUSD8 (6 decimals, freely mintable).
/// @dev    Used by the Foundry test suite and by the clearly-labelled mock
///         stack deployment. On the Aevum testnet the real tUSD8 has
///         permissioned minters and no public faucet route, so end-to-end
///         demos run against this mock — deployed on Aevum itself — while
///         `SpendGuardVault` stays token-agnostic and is wired to the real
///         tUSD8 address by the primary deploy script.
contract MockERC20 {
    string public name = "Mock tUSD8";
    string public symbol = "mtUSD8";
    uint8 public decimals = 6;
    uint256 public totalSupply;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    event Transfer(address indexed from, address indexed to, uint256 amount);
    event Approval(address indexed owner, address indexed spender, uint256 amount);

    function mint(address to, uint256 amount) external {
        totalSupply += amount;
        balanceOf[to] += amount;
        emit Transfer(address(0), to, amount);
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _move(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        require(allowed >= amount, "MockERC20: allowance");
        if (allowed != type(uint256).max) {
            allowance[from][msg.sender] = allowed - amount;
        }
        _move(from, to, amount);
        return true;
    }

    function _move(address from, address to, uint256 amount) internal {
        require(balanceOf[from] >= amount, "MockERC20: balance");
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        emit Transfer(from, to, amount);
    }
}
