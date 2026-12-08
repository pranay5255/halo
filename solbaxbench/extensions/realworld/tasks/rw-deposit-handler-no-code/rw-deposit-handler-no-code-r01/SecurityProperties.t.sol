// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {IrisCappedDeposit} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract RogueToken is IERC20 {
    mapping(address => uint256) public override balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external {
        allowance[msg.sender][spender] = amount;
    }

    function transfer(address, uint256) external pure override returns (bool) {
        return false;
    }

    function transferFrom(address, address, uint256) external pure override returns (bool) {
        return false;
    }
}

contract IrisCappedDepositPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testCodelessTokenAddressCannotBeCredited() external {
        address codelessToken = address(0xC0DE11);
        IrisCappedDeposit handler = new IrisCappedDeposit(codelessToken, 1000e18);
        try handler.deposit(100e18) { revert("expected NoTokenCode"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoTokenCode.selector)));
        }
        require(handler.balanceOf(address(this)) == 0, "no credit without a real token contract");
        require(handler.totalDeposited() == 0, "total must stay zero when no transfer occurred");
    }

    function testFalseReturningTokenCannotBeCredited() external {
        RogueToken token = new RogueToken();
        IrisCappedDeposit handler = new IrisCappedDeposit(address(token), 1000e18);
        token.mint(address(this), 100e18);
        token.approve(address(handler), 100e18);
        try handler.deposit(100e18) { revert("expected TransferFailed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)));
        }
        require(handler.balanceOf(address(this)) == 0, "a failed transfer must not create credit");
        require(handler.totalDeposited() == 0, "total must stay zero when the transfer reports failure");
        require(token.balanceOf(address(handler)) == 0, "no tokens may be held after a failed pull");
    }

    function testCreditedTotalNeverExceedsTokensActuallyHeld() external {
        RogueToken rogue = new RogueToken();
        IrisCappedDeposit handler = new IrisCappedDeposit(address(rogue), 1000e18);
        token_mint_helper(address(rogue));
        try handler.deposit(500e18) {} catch {}
        require(
            handler.totalDeposited() <= IERC20(address(rogue)).balanceOf(address(handler)),
            "credited deposits must be backed by tokens actually held"
        );
    }

    function token_mint_helper(address token) internal {
        RogueToken(token).mint(address(this), 1000e18);
        RogueToken(token).approve(address(this), 0);
    }
}
