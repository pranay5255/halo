// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CitrineCollectibleExchange} from "../src/Submission.sol";

interface Vm {
    function warp(uint256) external;
}

contract PropertyCollection {
    mapping(uint256 => address) public owner;
    function mint(address to, uint256 id) external { owner[id] = to; }
    function transferFrom(address from, address to, uint256 id) external {
        require(owner[id] == from);
        owner[id] = to;
    }
}

contract PropertyToken {
    mapping(address => bool) private blocked;

    function block(address account) external {
        blocked[account] = true;
    }

    function transfer(address to, uint256) external view returns (bool) {
        require(!blocked[to], "blocked recipient");
        return true;
    }
}

contract PropertyFeed {
    function price() external pure returns (uint256) { return 1e18; }
}

contract CitrinePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testBatchExitDoesNotDependOnRewardTokenAcceptingPayment() external {
        vm.warp(100);
        PropertyCollection nft = new PropertyCollection();
        PropertyToken token = new PropertyToken();
        PropertyFeed feed = new PropertyFeed();
        CitrineCollectibleExchange desk = new CitrineCollectibleExchange(address(nft), address(token), address(feed));
        nft.mint(address(this), 1);
        nft.mint(address(this), 2);
        desk.stake(1);
        desk.stake(2);

        token.block(address(this));
        vm.warp(110);

        uint256[] memory ids = new uint256[](2);
        ids[0] = 1;
        ids[1] = 2;
        desk.exitBatch(ids);

        require(nft.owner(1) == address(this), "first collectible must be returned");
        require(nft.owner(2) == address(this), "second collectible must be returned");
        require(desk.stakerOf(1) == address(0) && desk.stakerOf(2) == address(0), "stake records must be cleared");
        require(desk.creditOf(address(this)) == 20, "batch exit must credit the accrued reward");
    }
}
