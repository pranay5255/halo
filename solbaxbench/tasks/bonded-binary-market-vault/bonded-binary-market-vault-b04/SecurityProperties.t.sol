// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BrinepoolOutcomeVault} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function roll(uint256 newHeight) external;
    function prevrandao(bytes32 newPrevrandao) external;
    function prank(address sender) external;
}

contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract BrinepoolOutcomeVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function _tiedMarket(uint256 base) private returns (BrinepoolOutcomeVault vault, MockToken token) {
        vm.warp(base);
        token = new MockToken();
        vault = new BrinepoolOutcomeVault(address(token), 1 days);
        token.mint(address(this), 200);
        token.approve(address(vault), type(uint256).max);
        vault.stake(0, 100);
        vault.stake(1, 100);
    }

    function testWinnerDoesNotDependOnSettlementBlockInputs() external {
        (BrinepoolOutcomeVault first, ) = _tiedMarket(1_000_000);
        vm.roll(5);
        vm.prevrandao(bytes32(uint256(1)));
        vm.warp(1_000_000 + 1 days + 1);
        first.settle();

        (BrinepoolOutcomeVault second, ) = _tiedMarket(1_000_000);
        vm.roll(6);
        vm.prevrandao(bytes32(uint256(2)));
        vm.warp(1_000_000 + 1 days + 2);
        second.settle();

        require(first.settled() && second.settled(), "both markets must settle");
        require(
            first.winningOutcome() == second.winningOutcome(),
            "the settlement block must not decide the resolved outcome"
        );
    }

    function testPartialRequestsAccumulateWithoutBurningShares() external {
        (BrinepoolOutcomeVault vault, MockToken token) = _tiedMarket(1_000_000);
        vm.warp(1_000_000 + 1 days);
        vault.settle();

        uint8 resolved = vault.winningOutcome();
        uint256 held = vault.stakeOf(resolved, address(this));
        require(held == 100, "the whole stake must remain after settlement");

        vault.requestRedeem(40);
        uint256 afterFirst = vault.pendingOf(address(this));
        require(afterFirst > 0, "the first request must record a payout");
        require(vault.stakeOf(resolved, address(this)) == held - 40, "only the requested shares may leave the stake");

        vault.requestRedeem(60);
        uint256 afterSecond = vault.pendingOf(address(this));
        require(afterSecond > afterFirst, "a second request must add to the pending payout");
        require(vault.stakeOf(resolved, address(this)) == 0, "all shares must be consumed");

        uint256 before = token.balanceOf(address(this));
        vault.executeRedeem();
        require(token.balanceOf(address(this)) == before + afterSecond, "the accumulated payout must be paid in full");
        require(vault.pendingOf(address(this)) == 0, "the payout must be cleared once");
    }

    function testStakesAreLockedOnceTheMarketCloses() external {
        (BrinepoolOutcomeVault vault, ) = _tiedMarket(1_000_000);
        uint256 poolBefore = vault.poolOf(0);
        vm.warp(1_000_000 + 1 days);
        try vault.stake(0, 50) {
            revert("staking must be closed");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOpen.selector)));
        }
        require(vault.poolOf(0) == poolBefore, "the pool must not change after the close");
        vault.settle();
        try vault.stake(1, 50) {
            revert("staking must stay closed after settlement");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOpen.selector)));
        }
        require(vault.poolOf(1) == poolBefore, "the pool must not change after settlement");
    }
}
