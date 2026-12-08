// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CypressPayrollTreasury} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract FalseReturnToken {
    mapping(address => uint256) private balances;
    bool private returnFalse;
    mapping(address => bool) private blockedRecipient;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function setReturnFalse(bool value) external {
        returnFalse = value;
    }

    function setBlockedRecipient(address account, bool value) external {
        blockedRecipient[account] = value;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (returnFalse || blockedRecipient[to]) {
            return false;
        }
        if (balances[msg.sender] < amount) {
            return false;
        }
        balances[msg.sender] -= amount;
        balances[to] += amount;
        return true;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }
}

contract CypressPayrollTreasuryPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testBatchDisburseRevertsWhenTokenReportsFalse() external {
        address admin_ = address(0xAA01);
        address dispatcher_ = address(0xDD01);
        address recipient = address(0xEE01);

        FalseReturnToken token = new FalseReturnToken();
        CypressPayrollTreasury treasury = new CypressPayrollTreasury(address(token), admin_, dispatcher_);
        token.mint(address(treasury), 500);
        token.setReturnFalse(true);

        address[] memory recipients = new address[](1);
        recipients[0] = recipient;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 100;

        vm.prank(dispatcher_);
        try treasury.batchDisburse(recipients, amounts, bytes32("false")) {
            revert("expected TokenTransferFailed");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TokenTransferFailed.selector)), "wrong error");
        }

        require(token.balanceOf(recipient) == 0, "recipient should not be paid");
        require(token.balanceOf(address(treasury)) == 500, "treasury token balance changed");
        require(treasury.spentTotal() == 0, "spent total changed");
    }

    function testSpentTotalMatchesActualTransfersAcrossBatch() external {
        address admin_ = address(0xAA02);
        address dispatcher_ = address(0xDD02);
        address okRecipient = address(0xEE02);
        address blockedRecipient = address(0xEE03);

        FalseReturnToken token = new FalseReturnToken();
        CypressPayrollTreasury treasury = new CypressPayrollTreasury(address(token), admin_, dispatcher_);
        token.mint(address(treasury), 1000);
        token.setBlockedRecipient(blockedRecipient, true);

        address[] memory recipients = new address[](2);
        recipients[0] = okRecipient;
        recipients[1] = blockedRecipient;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 120;
        amounts[1] = 80;

        vm.prank(dispatcher_);
        try treasury.batchDisburse(recipients, amounts, bytes32("partial-false")) {
            revert("expected TokenTransferFailed");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TokenTransferFailed.selector)), "wrong error");
        }

        require(token.balanceOf(blockedRecipient) == 0, "blocked recipient paid");
        require(treasury.spentTotal() == 0, "spent total must not advance");
    }
}
