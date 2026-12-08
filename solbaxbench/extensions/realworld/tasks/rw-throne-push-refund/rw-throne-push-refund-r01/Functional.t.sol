// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {EmberThrone} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract EmberThroneFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event SeatTaken(address indexed bidder, uint256 amount, address indexed previousHolder, uint256 refundAmount);
    event RefundClaimed(address indexed account, uint256 amount);

    function testFirstBidTakesSeatAndEmits() external {
        EmberThrone throne = new EmberThrone();
        vm.deal(address(this), 5 ether);
        vm.expectEmit(true, true, false, true, address(throne));
        emit SeatTaken(address(this), 1 ether, address(0), 0);
        throne.bid{value: 1 ether}();
        require(throne.currentHolder() == address(this));
        require(throne.highestBid() == 1 ether);
        require(throne.totalContributed(address(this)) == 1 ether);
        require(throne.pendingRefund(address(this)) == 0);
        require(throne.contributionCap() == 10 ether);
        require(address(throne).balance == 1 ether);
    }

    function testHigherBidReplacesHolderAndEmits() external {
        EmberThrone throne = new EmberThrone();
        address first = address(0xF1257);
        address second = address(0x5EC0D);
        vm.deal(first, 2 ether);
        vm.deal(second, 3 ether);
        vm.prank(first);
        throne.bid{value: 1 ether}();
        vm.expectEmit(true, true, false, true, address(throne));
        emit SeatTaken(second, 2 ether, first, 1 ether);
        vm.prank(second);
        throne.bid{value: 2 ether}();
        require(throne.currentHolder() == second);
        require(throne.highestBid() == 2 ether);
        require(throne.totalContributed(second) == 2 ether);
        require(throne.totalContributed(first) == 1 ether);
        require(address(throne).balance >= throne.highestBid());
    }

    function testEqualBidReverts() external {
        EmberThrone throne = new EmberThrone();
        address other = address(0xBEEF);
        vm.deal(address(this), 2 ether);
        vm.deal(other, 2 ether);
        throne.bid{value: 1 ether}();
        vm.prank(other);
        try throne.bid{value: 1 ether}() { revert("expected BidTooLow"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BidTooLow.selector)));
        }
        require(throne.currentHolder() == address(this));
        require(throne.highestBid() == 1 ether);
    }

    function testLowerBidReverts() external {
        EmberThrone throne = new EmberThrone();
        address other = address(0xBEEF);
        vm.deal(address(this), 3 ether);
        vm.deal(other, 3 ether);
        throne.bid{value: 2 ether}();
        vm.prank(other);
        try throne.bid{value: 1 ether}() { revert("expected BidTooLow"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BidTooLow.selector)));
        }
        require(throne.highestBid() == 2 ether);
        require(throne.currentHolder() == address(this));
    }

    function testZeroBidReverts() external {
        EmberThrone throne = new EmberThrone();
        vm.deal(address(this), 1 ether);
        try throne.bid{value: 0}() { revert("expected ZeroBid"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroBid.selector)));
        }
        require(throne.currentHolder() == address(0));
        require(throne.highestBid() == 0);
        require(throne.totalContributed(address(this)) == 0);
    }

    function testSingleBidAboveCapReverts() external {
        EmberThrone throne = new EmberThrone();
        vm.deal(address(this), 12 ether);
        try throne.bid{value: 11 ether}() { revert("expected ContributionCapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ContributionCapExceeded.selector, 11 ether, 10 ether)));
        }
        require(throne.currentHolder() == address(0));
        require(throne.highestBid() == 0);
        require(throne.totalContributed(address(this)) == 0);
    }

    function testBidAtExactCapSucceedsThenNextReverts() external {
        EmberThrone throne = new EmberThrone();
        address whale = address(0xD1CE);
        vm.deal(whale, 20 ether);
        vm.prank(whale);
        throne.bid{value: 4 ether}();
        vm.prank(whale);
        throne.bid{value: 6 ether}();
        require(throne.totalContributed(whale) == 10 ether);
        require(throne.contributionCap() == 10 ether);
        require(throne.highestBid() == 6 ether);
        require(throne.currentHolder() == whale);
        vm.prank(whale);
        try throne.bid{value: 7 ether}() { revert("expected ContributionCapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ContributionCapExceeded.selector, 17 ether, 10 ether)));
        }
        require(throne.highestBid() == 6 ether);
        require(throne.currentHolder() == whale);
        require(throne.totalContributed(whale) == 10 ether);
    }

    function testClaimRefundWithoutRefundReverts() external {
        EmberThrone throne = new EmberThrone();
        vm.deal(address(this), 2 ether);
        throne.bid{value: 1 ether}();
        try throne.claimRefund() { revert("expected NoRefund"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoRefund.selector)));
        }
        require(throne.pendingRefund(address(this)) == 0);
    }

    function testContributionsTrackedPerAccount() external {
        EmberThrone throne = new EmberThrone();
        address a = address(0xA11CE);
        address b = address(0xB0B);
        vm.deal(a, 3 ether);
        vm.deal(b, 3 ether);
        vm.prank(a);
        throne.bid{value: 1 ether}();
        vm.prank(b);
        throne.bid{value: 2 ether}();
        vm.prank(a);
        try throne.bid{value: 2 ether}() { revert("expected BidTooLow"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BidTooLow.selector)));
        }
        require(throne.totalContributed(a) == 1 ether);
        require(throne.totalContributed(b) == 2 ether);
        require(throne.currentHolder() == b);
        require(throne.highestBid() == 2 ether);
    }
}
