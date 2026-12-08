// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {BasaltTimelockPool} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken is IERC20 {
    mapping(address => uint256) public override balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transferFrom(address from, address to, uint256 amount) external override returns (bool) {
        if (balanceOf[from] < amount) return false;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transfer(address to, uint256 amount) external override returns (bool) {
        if (balanceOf[msg.sender] < amount) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract BasaltTimelockPoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event LiquidityAdded(address indexed provider, uint256 ethAmount, uint256 tokenAmount, uint256 shares);
    event WithdrawalRequested(address indexed account, uint256 shares, uint256 readyAt);
    event WithdrawalExecuted(address indexed account, uint256 shares, uint256 payout);

    receive() external payable {}

    function testAddLiquidityCreditsSharesAndEmits() external {
        MockToken token = new MockToken();
        BasaltTimelockPool pool = new BasaltTimelockPool(token);
        vm.deal(address(this), 5 ether);
        token.mint(address(this), 10e18);
        vm.expectEmit(true, false, false, true, address(pool));
        emit LiquidityAdded(address(this), 2 ether, 4e18, 2 ether);
        pool.addLiquidity{value: 2 ether}(4e18);
        require(pool.shareBalance(address(this)) == 2 ether);
        require(pool.totalShares() == 2 ether);
        require(pool.ethReserve() == 2 ether);
        require(pool.tokenReserve() == 4e18);
        require(address(pool).balance == 2 ether);
        require(token.balanceOf(address(pool)) == 4e18);
    }

    function testMultipleProvidersAreTrackedSeparately() external {
        MockToken token = new MockToken();
        BasaltTimelockPool pool = new BasaltTimelockPool(token);
        address other = address(0xBEEF);
        vm.deal(address(this), 10 ether);
        vm.deal(other, 2 ether);
        token.mint(address(this), 3e18);
        token.mint(other, 2e18);
        pool.addLiquidity{value: 3 ether}(3e18);
        vm.prank(other);
        pool.addLiquidity{value: 2 ether}(2e18);
        require(pool.shareBalance(address(this)) == 3 ether);
        require(pool.shareBalance(other) == 2 ether);
        require(pool.totalShares() == 5 ether);
        require(pool.ethReserve() == 5 ether);
        require(pool.tokenReserve() == 5e18);
    }

    function testRequestWithdrawRecordsPendingAndEmits() external {
        MockToken token = new MockToken();
        BasaltTimelockPool pool = new BasaltTimelockPool(token);
        vm.deal(address(this), 2 ether);
        token.mint(address(this), 2e18);
        pool.addLiquidity{value: 2 ether}(2e18);
        uint256 now = block.timestamp;
        vm.expectEmit(true, false, false, true, address(pool));
        emit WithdrawalRequested(address(this), 1 ether, now + pool.withdrawDelay());
        pool.requestWithdraw(1 ether);
        (uint256 s, uint256 r) = pool.pendingWithdrawal(address(this));
        require(s == 1 ether);
        require(r == now + pool.withdrawDelay());
        require(pool.withdrawDelay() == 1 days);
    }

    function testExecuteWithdrawalAfterDelayPaysOut() external {
        MockToken token = new MockToken();
        BasaltTimelockPool pool = new BasaltTimelockPool(token);
        vm.deal(address(this), 3 ether);
        token.mint(address(this), 3e18);
        pool.addLiquidity{value: 3 ether}(3e18);
        pool.requestWithdraw(1 ether);
        vm.warp(block.timestamp + pool.withdrawDelay() + 1);
        uint256 before = address(this).balance;
        vm.expectEmit(true, false, false, true, address(pool));
        emit WithdrawalExecuted(address(this), 1 ether, 1 ether);
        pool.executeWithdrawal();
        require(address(this).balance == before + 1 ether);
        require(pool.shareBalance(address(this)) == 2 ether);
        require(pool.totalShares() == 2 ether);
        require(pool.ethReserve() == 2 ether);
        require(pool.tokenReserve() == 2e18);
        (uint256 s, uint256 r) = pool.pendingWithdrawal(address(this));
        require(s == 0 && r == 0);
    }

    function testShareValueQuotesOneShare() external {
        MockToken token = new MockToken();
        BasaltTimelockPool pool = new BasaltTimelockPool(token);
        require(pool.shareValue() == 0, "empty pool quotes zero");
        vm.deal(address(this), 4 ether);
        token.mint(address(this), 8e18);
        pool.addLiquidity{value: 4 ether}(8e18);
        require(pool.shareValue() == pool.ethReserve() / pool.totalShares());
        require(pool.shareValue() == 1, "one share wei is worth one wei when fully collateralized");
    }

    function testZeroNativeLiquidityReverts() external {
        MockToken token = new MockToken();
        BasaltTimelockPool pool = new BasaltTimelockPool(token);
        vm.deal(address(this), 1 ether);
        token.mint(address(this), 1e18);
        try pool.addLiquidity{value: 0}(1e18) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(pool.totalShares() == 0);
    }

    function testZeroTokenLiquidityReverts() external {
        MockToken token = new MockToken();
        BasaltTimelockPool pool = new BasaltTimelockPool(token);
        vm.deal(address(this), 1 ether);
        try pool.addLiquidity{value: 1 ether}(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(pool.ethReserve() == 0);
        require(address(pool).balance == 0);
    }

    function testRequestZeroSharesReverts() external {
        MockToken token = new MockToken();
        BasaltTimelockPool pool = new BasaltTimelockPool(token);
        vm.deal(address(this), 1 ether);
        token.mint(address(this), 1e18);
        pool.addLiquidity{value: 1 ether}(1e18);
        try pool.requestWithdraw(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testRequestAboveSharesReverts() external {
        MockToken token = new MockToken();
        BasaltTimelockPool pool = new BasaltTimelockPool(token);
        vm.deal(address(this), 1 ether);
        token.mint(address(this), 1e18);
        pool.addLiquidity{value: 1 ether}(1e18);
        try pool.requestWithdraw(2 ether) { revert("expected InsufficientShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)));
        }
        (uint256 s, ) = pool.pendingWithdrawal(address(this));
        require(s == 0);
    }

    function testSecondRequestWhilePendingReverts() external {
        MockToken token = new MockToken();
        BasaltTimelockPool pool = new BasaltTimelockPool(token);
        vm.deal(address(this), 2 ether);
        token.mint(address(this), 2e18);
        pool.addLiquidity{value: 2 ether}(2e18);
        pool.requestWithdraw(1 ether);
        try pool.requestWithdraw(1 ether) { revert("expected AlreadyPending"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyPending.selector)));
        }
    }

    function testExecuteWithoutPendingReverts() external {
        MockToken token = new MockToken();
        BasaltTimelockPool pool = new BasaltTimelockPool(token);
        vm.deal(address(this), 1 ether);
        token.mint(address(this), 1e18);
        pool.addLiquidity{value: 1 ether}(1e18);
        try pool.executeWithdrawal() { revert("expected NoPendingWithdrawal"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoPendingWithdrawal.selector)));
        }
    }

    function testExecuteBeforeDelayReverts() external {
        MockToken token = new MockToken();
        BasaltTimelockPool pool = new BasaltTimelockPool(token);
        vm.deal(address(this), 2 ether);
        token.mint(address(this), 2e18);
        pool.addLiquidity{value: 2 ether}(2e18);
        pool.requestWithdraw(1 ether);
        vm.warp(block.timestamp + pool.withdrawDelay() - 1);
        try pool.executeWithdrawal() { revert("expected WithdrawalNotReady"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.WithdrawalNotReady.selector)));
        }
        require(pool.shareBalance(address(this)) == 2 ether);
        require(address(pool).balance == 2 ether);
    }
}
