// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BasaltPairPool} from "../src/Submission.sol";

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

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract BasaltPairPoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Contributed(address indexed account, uint256 amount, uint256 sharesMinted);
    event Withdrawn(address indexed account, uint256 sharesBurned, uint256 amountPaid);
    event AssetSeeded(address indexed token, uint256 amount);

    receive() external payable {}

    function testContributeMintsSharesAndEmits() external {
        BasaltPairPool pool = new BasaltPairPool();
        vm.deal(address(this), 5 ether);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Contributed(address(this), 2 ether, 2 ether);
        pool.contribute{value: 2 ether}();
        require(pool.balanceOf(address(this)) == 2 ether);
        require(pool.contributedOf(address(this)) == 2 ether);
        require(pool.totalShares() == 2 ether);
        require(pool.maxContribution() == 100 ether);
        require(address(pool).balance == 2 ether);
    }

    function testContributionCapEnforcedAcrossCalls() external {
        BasaltPairPool pool = new BasaltPairPool();
        vm.deal(address(this), 101 ether);
        pool.contribute{value: 60 ether}();
        pool.contribute{value: 40 ether}();
        require(pool.contributedOf(address(this)) == 100 ether);
        try pool.contribute{value: 1 ether}() { revert("expected CapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector)));
        }
        require(pool.contributedOf(address(this)) == 100 ether);
        require(address(pool).balance == 100 ether);
    }

    function testZeroContributionReverts() external {
        BasaltPairPool pool = new BasaltPairPool();
        vm.deal(address(this), 1 ether);
        try pool.contribute{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(pool.totalShares() == 0);
        require(pool.sharePrice() == 0);
    }

    function testSeedAssetPullsTokenAndRaisesSharePrice() external {
        BasaltPairPool pool = new BasaltPairPool();
        MockToken token = new MockToken();
        token.mint(address(this), 4 ether);
        token.approve(address(pool), 4 ether);
        vm.deal(address(this), 2 ether);
        pool.contribute{value: 2 ether}();
        vm.expectEmit(true, false, false, true, address(pool));
        emit AssetSeeded(address(token), 2 ether);
        pool.seedAsset(address(token), 2 ether);
        require(token.balanceOf(address(pool)) == 2 ether);
        require(pool.sharePrice() == 2 ether);
    }

    function testZeroSeedReverts() external {
        BasaltPairPool pool = new BasaltPairPool();
        MockToken token = new MockToken();
        try pool.seedAsset(address(token), 0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testWithdrawPaysNativeAndEmits() external {
        BasaltPairPool pool = new BasaltPairPool();
        vm.deal(address(this), 4 ether);
        pool.contribute{value: 2 ether}();
        vm.expectEmit(true, false, false, true, address(pool));
        emit Withdrawn(address(this), 1 ether, 1 ether);
        pool.withdraw(1 ether);
        require(pool.balanceOf(address(this)) == 1 ether);
        require(pool.totalShares() == 1 ether);
        require(address(this).balance == 3 ether);
        require(address(pool).balance == 1 ether);
    }

    function testWithdrawRevertCases() external {
        BasaltPairPool pool = new BasaltPairPool();
        vm.deal(address(this), 2 ether);
        pool.contribute{value: 2 ether}();
        try pool.withdraw(0) { revert("expected ZeroShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroShares.selector)));
        }
        try pool.withdraw(3 ether) { revert("expected InsufficientShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)));
        }
        require(pool.balanceOf(address(this)) == 2 ether);
        require(address(pool).balance == 2 ether);
    }

    function testSecondContributorGetsProportionalShares() external {
        BasaltPairPool pool = new BasaltPairPool();
        address other = address(0xBEEF);
        vm.deal(address(this), 2 ether);
        vm.deal(other, 2 ether);
        pool.contribute{value: 2 ether}();
        vm.prank(other);
        pool.contribute{value: 2 ether}();
        require(pool.balanceOf(address(this)) == 2 ether);
        require(pool.balanceOf(other) == 2 ether);
        require(pool.totalShares() == 4 ether);
        require(pool.contributedOf(other) == 2 ether);
        require(pool.sharePrice() == 1 ether);
    }
}
