// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {AspenMerkleFeeDrop} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract MockToken is IERC20 {
    mapping(address => uint256) private balances;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function transfer(address to, uint256 amount) external override returns (bool) {
        if (balances[msg.sender] < amount) {
            return false;
        }
        balances[msg.sender] -= amount;
        balances[to] += amount;
        return true;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return balances[account];
    }
}

contract AspenMerkleFeeDropPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRogueCannotRewriteFeeSchedule() external {
        MockToken token = new MockToken();
        AspenMerkleFeeDrop drop = new AspenMerkleFeeDrop(token, bytes32(uint256(1)), address(0x1111), 100, 500, 500, 1000, 1500);
        address rogue = address(0xBAD1);

        vm.prank(rogue);
        try drop.setFeeTiers(10, 0, 20, 0, 0) {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)), "wrong error");
        }

        require(drop.thresholdOne() == 100, "threshold one changed");
        require(drop.thresholdTwo() == 500, "threshold two changed");
        require(drop.feeBpsOne() == 500, "fee bps one changed");
        require(drop.feeBpsTwo() == 1000, "fee bps two changed");
        require(drop.feeBpsThree() == 1500, "fee bps three changed");
    }

    function testRogueCannotReduceFeesBeforeAnotherUsersClaim() external {
        MockToken token = new MockToken();
        address user = address(0xCA11);
        address collector = address(0xFEE1);
        uint256 amount = 900;
        bytes32 leaf = _leaf(user, amount);

        AspenMerkleFeeDrop drop = new AspenMerkleFeeDrop(token, leaf, collector, 100, 500, 500, 1000, 1500);
        token.mint(address(drop), 2000);

        vm.prank(address(0xBAD2));
        try drop.setFeeTiers(10, 0, 20, 0, 0) {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)), "wrong error");
        }

        vm.prank(user);
        drop.claim(amount, new bytes32[](0));

        require(token.balanceOf(user) == 765, "user received modified amount");
        require(token.balanceOf(collector) == 135, "collector did not receive configured fee");
    }

    function _leaf(address account, uint256 amount) private pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(account, amount))));
    }
}
