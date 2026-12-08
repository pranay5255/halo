// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BorealisBatchToken} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract BorealisBatchTokenPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testBatchTotalCannotWrapBelowSumOfAmounts() external {
        BorealisBatchToken token = new BorealisBatchToken(1000);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        address[] memory recipients = new address[](2);
        recipients[0] = alice;
        recipients[1] = bob;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = uint256(1) << 64;
        amounts[1] = uint256(1) << 64;
        vm.prank(address(this));
        try token.requestBatchTransfer(recipients, amounts) returns (uint256 id) {
            token.executeBatchTransfer(id);
            require(token.balanceOf(alice) + token.balanceOf(bob) <= token.totalSupply(), "batch credits exceeded supply");
            require(token.balanceOf(address(this)) + token.balanceOf(alice) + token.balanceOf(bob) == token.totalSupply(), "balances must conserve supply");
        } catch {
            require(token.batchRequestCount() == 0, "oversized request must not be recorded");
            require(token.balanceOf(address(this)) == 1000, "owner balance must be unchanged");
        }
    }

    function testSingleAmountCannotBeNarrowedIntoSmallTotal() external {
        BorealisBatchToken token = new BorealisBatchToken(1000);
        address alice = address(0xA11CE);
        address[] memory recipients = new address[](1);
        recipients[0] = alice;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = (uint256(1) << 64) + 500;
        vm.prank(address(this));
        try token.requestBatchTransfer(recipients, amounts) returns (uint256 id) {
            token.executeBatchTransfer(id);
            require(token.balanceOf(alice) <= token.totalSupply(), "single recipient credit exceeded supply");
            require(token.balanceOf(address(this)) + token.balanceOf(alice) == token.totalSupply(), "balances must conserve supply");
        } catch {
            require(token.batchRequestCount() == 0, "oversized request must not be recorded");
            require(token.balanceOf(alice) == 0, "no credit may be recorded");
        }
    }
}
