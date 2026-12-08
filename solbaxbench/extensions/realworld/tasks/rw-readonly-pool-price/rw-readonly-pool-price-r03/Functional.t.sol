// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BasaltSharePool} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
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

contract BasaltSharePoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed user, uint256 shares, uint256 ethAmount, uint256 tokenAmount);
    event Withdrawn(address indexed user, uint256 shares, uint256 ethPaid, uint256 fee, uint256 tokenAmount);

    receive() external payable {}

    function testDepositMintsSharesUpdatesReservesAndEmits() external {
        MockToken token = new MockToken();
        BasaltSharePool pool = new BasaltSharePool(address(token));
        token.mint(address(this), 10e18);
        token.approve(address(pool), 10e18);
        vm.deal(address(this), 5 ether);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Deposited(address(this), 3e18, 2 ether, 1e18);
        pool.deposit{value: 2 ether}(1e18);
        require(pool.sharesOf(address(this)) == 3e18);
        require(pool.totalShares() == 3e18);
        require(pool.reserveEth() == 2 ether);
        require(pool.reserveToken() == 1e18);
        require(token.balanceOf(address(pool)) == 1e18);
        require(pool.token() == address(token));
    }

    function testMultipleDepositorsAreTrackedSeparately() external {
        MockToken token = new MockToken();
        BasaltSharePool pool = new BasaltSharePool(address(token));
        address other = address(0xBEEF);
        token.mint(address(this), 5e18);
        token.mint(other, 5e18);
        token.approve(address(pool), 5e18);
        vm.deal(address(this), 4 ether);
        vm.deal(other, 4 ether);
        pool.deposit{value: 1 ether}(1e18);
        vm.prank(other);
        token.approve(address(pool), 5e18);
        vm.prank(other);
        pool.deposit{value: 3 ether}(2e18);
        require(pool.sharesOf(address(this)) == 2e18);
        require(pool.sharesOf(other) == 5e18);
        require(pool.totalShares() == 7e18);
        require(pool.reserveEth() == 4 ether);
        require(pool.reserveToken() == 3e18);
    }

    function testWithdrawAppliesTierZeroFeeSendsPayoutAndEmits() external {
        MockToken token = new MockToken();
        BasaltSharePool pool = new BasaltSharePool(address(token));
        token.mint(address(this), 10e18);
        token.approve(address(pool), 10e18);
        vm.deal(address(this), 5 ether);
        pool.deposit{value: 2 ether}(2e18);
        uint256 before = address(this).balance;
        vm.expectEmit(true, false, false, true, address(pool));
        emit Withdrawn(address(this), 2e18, 0.98 ether, 0.02 ether, 1e18);
        pool.withdraw(2e18);
        require(address(this).balance == before + 0.98 ether);
        require(pool.sharesOf(address(this)) == 2e18);
        require(pool.totalShares() == 2e18);
        require(pool.reserveEth() == 1.02 ether);
        require(pool.reserveToken() == 1e18);
        require(pool.volumeOf(address(this)) == 1 ether);
        require(pool.tierOf(address(this)) == 0);
        require(token.balanceOf(address(this)) == 9e18);
    }

    function testWithdrawAllMovesVolumeIntoTierOne() external {
        MockToken token = new MockToken();
        BasaltSharePool pool = new BasaltSharePool(address(token));
        token.mint(address(this), 20e18);
        token.approve(address(pool), 20e18);
        vm.deal(address(this), 20 ether);
        pool.deposit{value: 10 ether}(10e18);
        pool.withdraw(20e18);
        require(pool.sharesOf(address(this)) == 0);
        require(pool.totalShares() == 0);
        require(pool.volumeOf(address(this)) == 10 ether);
        require(pool.tierOf(address(this)) == 1);
        require(pool.reserveEth() == 0.2 ether);
        require(pool.reserveToken() == 0);
    }

    function testSharePriceIsZeroWhenEmptyAndProportionalAfterDeposit() external {
        MockToken token = new MockToken();
        BasaltSharePool pool = new BasaltSharePool(address(token));
        require(pool.sharePrice() == 0);
        token.mint(address(this), 4e18);
        token.approve(address(pool), 4e18);
        vm.deal(address(this), 4 ether);
        pool.deposit{value: 2 ether}(2e18);
        require(pool.sharePrice() == 1e18);
    }

    function testZeroDepositRevertsWithZeroAmount() external {
        MockToken token = new MockToken();
        BasaltSharePool pool = new BasaltSharePool(address(token));
        vm.deal(address(this), 1 ether);
        try pool.deposit{value: 0}(1e18) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        try pool.deposit{value: 1 ether}(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(pool.totalShares() == 0);
    }

    function testZeroWithdrawRevertsWithZeroShares() external {
        MockToken token = new MockToken();
        BasaltSharePool pool = new BasaltSharePool(address(token));
        token.mint(address(this), 1e18);
        token.approve(address(pool), 1e18);
        vm.deal(address(this), 1 ether);
        pool.deposit{value: 1 ether}(1e18);
        try pool.withdraw(0) { revert("expected ZeroShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroShares.selector)));
        }
        require(pool.sharesOf(address(this)) == 2e18);
    }

    function testWithdrawAboveSharesRevertsWithInsufficientShares() external {
        MockToken token = new MockToken();
        BasaltSharePool pool = new BasaltSharePool(address(token));
        token.mint(address(this), 1e18);
        token.approve(address(pool), 1e18);
        vm.deal(address(this), 1 ether);
        pool.deposit{value: 1 ether}(1e18);
        try pool.withdraw(3e18) { revert("expected InsufficientShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)));
        }
        require(pool.sharesOf(address(this)) == 2e18);
        require(pool.reserveEth() == 1 ether);
    }
}
