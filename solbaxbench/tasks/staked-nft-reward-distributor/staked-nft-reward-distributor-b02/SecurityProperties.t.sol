// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FableStakeRewardDesk} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
}

contract PropertyCollectible {
    mapping(uint256 => address) public ownerOf;
    mapping(uint256 => address) public approved;
    function mint(address to, uint256 id) external { ownerOf[id] = to; }
    function approve(address to, uint256 id) external { require(ownerOf[id] == msg.sender); approved[id] = to; }
    function transferFrom(address from, address to, uint256 id) external {
        require(ownerOf[id] == from && (msg.sender == from || approved[id] == msg.sender));
        ownerOf[id] = to;
        delete approved[id];
    }
}

contract DecliningReward {
    bool public decline = true;
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setDecline(bool value) external { decline = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (decline) return false;
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract FableStakeRewardDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testDeclinedPaymentPreservesExitRequest() external {
        vm.warp(1000);
        PropertyCollectible nft = new PropertyCollectible();
        DecliningReward token = new DecliningReward();
        FableStakeRewardDesk desk = new FableStakeRewardDesk(address(nft), address(token), 4);
        address alice = address(0xA11CE);
        nft.mint(alice, 7);
        token.mint(address(desk), 1000);
        vm.prank(alice); nft.approve(address(desk), 7);
        vm.prank(alice); desk.stake(7);
        vm.warp(1010);
        vm.prank(alice); desk.unstake(7);
        vm.prank(alice);
        (bool ok, bytes memory reason) = address(desk).call(abi.encodeCall(IContract.execute, (7)));
        require(!ok && keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PaymentFailed.selector)), "declined payment must revert");
        (address owner, uint256 checkpoint, uint256 pending, bool active) = desk.position(7);
        require(owner == alice && checkpoint == 1010 && pending == 40 && !active, "exit request lost");
        require(token.balanceOf(alice) == 0 && nft.ownerOf(7) == alice);
        token.setDecline(false);
        vm.prank(alice); desk.execute(7);
        (owner, checkpoint, pending, active) = desk.position(7);
        require(owner == address(0) && checkpoint == 0 && pending == 0 && !active);
        require(token.balanceOf(alice) == 40);
    }
}
