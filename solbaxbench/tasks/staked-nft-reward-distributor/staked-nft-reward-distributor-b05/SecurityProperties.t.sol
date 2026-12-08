// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ThornGalleryStaking} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
}

contract PropertyCollectible {
    mapping(uint256 => address) public ownerOf;
    mapping(uint256 => address) public approved;

    function mint(address to, uint256 id) external {
        require(ownerOf[id] == address(0));
        ownerOf[id] = to;
    }

    function approve(address spender, uint256 id) external {
        require(ownerOf[id] == msg.sender);
        approved[id] = spender;
    }

    function transferFrom(address from, address to, uint256 id) external {
        require(ownerOf[id] == from && to != address(0));
        require(msg.sender == from || approved[id] == msg.sender);
        ownerOf[id] = to;
        delete approved[id];
    }
}

contract ClaimReceiver {
    IContract private immutable vault;
    PropertyCollectible private immutable token;
    bool private entered;

    constructor(IContract vault_, PropertyCollectible token_) {
        vault = vault_;
        token = token_;
    }

    function depositToken(uint256 id) external {
        token.approve(address(vault), id);
        vault.stake(id);
    }

    function collect(uint256 id) external {
        vault.claim(id);
    }

    receive() external payable {
        if (!entered) {
            entered = true;
            try vault.claim(7) {} catch {}
        }
    }
}

contract ThornGalleryPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testClaimCannotPaySameRewardTwice() external {
        PropertyCollectible token = new PropertyCollectible();
        ThornGalleryStaking vault = new ThornGalleryStaking(address(token), address(this));
        ClaimReceiver receiver = new ClaimReceiver(IContract(address(vault)), token);
        token.mint(address(receiver), 7);
        receiver.depositToken(7);
        vm.deal(address(this), 2 ether);
        vault.fund{value: 2 ether}();
        vault.allocate(7, 1 ether);
        receiver.collect(7);
        require(address(receiver).balance == 1 ether, "reward paid more than once");
        require(vault.rewardOf(7) == 0, "reward not cleared");
        require(address(vault).balance >= vault.budget(), "budget not covered");
    }
}
