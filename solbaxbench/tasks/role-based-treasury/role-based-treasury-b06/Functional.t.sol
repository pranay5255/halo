// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CypressPayrollTreasury} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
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

contract CypressPayrollTreasuryFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event DispatcherUpdated(address indexed previousDispatcher, address indexed newDispatcher);
    event Disbursement(bytes32 indexed batchId, address indexed recipient, uint256 amount);
    event BatchDisbursed(address indexed caller, bytes32 indexed batchId, uint256 count, uint256 totalAmount);

    function testBatchDisbursePaysAllRecipientsAndEmits() external {
        address admin_ = address(0xA11);
        address dispatcher_ = address(0xD15);
        address alice = address(0x101);
        address bob = address(0x102);
        bytes32 batchId = keccak256("run-1");

        MockToken token = new MockToken();
        CypressPayrollTreasury treasury = new CypressPayrollTreasury(address(token), admin_, dispatcher_);
        token.mint(address(treasury), 1000);

        address[] memory recipients = new address[](2);
        recipients[0] = alice;
        recipients[1] = bob;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 150;
        amounts[1] = 250;

        vm.expectEmit(true, true, false, true, address(treasury));
        emit Disbursement(batchId, alice, 150);
        vm.expectEmit(true, true, false, true, address(treasury));
        emit Disbursement(batchId, bob, 250);
        vm.expectEmit(true, true, false, true, address(treasury));
        emit BatchDisbursed(dispatcher_, batchId, 2, 400);

        vm.prank(dispatcher_);
        uint256 total = treasury.batchDisburse(recipients, amounts, batchId);

        require(total == 400, "bad total");
        require(token.balanceOf(alice) == 150, "alice unpaid");
        require(token.balanceOf(bob) == 250, "bob unpaid");
        require(token.balanceOf(address(treasury)) == 600, "treasury balance wrong");
        require(treasury.spentTotal() == 400, "spent total wrong");
    }

    function testAdminCanUpdateDispatcherAndEmit() external {
        address admin_ = address(0xA12);
        address oldDispatcher = address(0xD16);
        address newDispatcher = address(0xD17);

        MockToken token = new MockToken();
        CypressPayrollTreasury treasury = new CypressPayrollTreasury(address(token), admin_, oldDispatcher);

        vm.expectEmit(true, true, false, false, address(treasury));
        emit DispatcherUpdated(oldDispatcher, newDispatcher);
        vm.prank(admin_);
        treasury.setDispatcher(newDispatcher);

        require(treasury.dispatcher() == newDispatcher, "dispatcher not updated");
        require(treasury.admin() == admin_, "admin changed");
        require(treasury.token() == address(token), "token changed");
    }

    function testNewDispatcherCanDisburseAfterUpdate() external {
        address admin_ = address(0xA13);
        address oldDispatcher = address(0xD18);
        address newDispatcher = address(0xD19);
        address recipient = address(0x201);

        MockToken token = new MockToken();
        CypressPayrollTreasury treasury = new CypressPayrollTreasury(address(token), admin_, oldDispatcher);
        token.mint(address(treasury), 500);

        vm.prank(admin_);
        treasury.setDispatcher(newDispatcher);

        address[] memory recipients = new address[](1);
        recipients[0] = recipient;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 77;

        vm.prank(newDispatcher);
        uint256 total = treasury.batchDisburse(recipients, amounts, bytes32("updated"));

        require(total == 77, "total mismatch");
        require(token.balanceOf(recipient) == 77, "recipient unpaid");
        require(treasury.spentTotal() == 77, "spent total mismatch");
    }

    function testNonDispatcherCannotBatchDisburse() external {
        address admin_ = address(0xA14);
        address dispatcher_ = address(0xD20);
        address stranger = address(0xBAD1);

        MockToken token = new MockToken();
        CypressPayrollTreasury treasury = new CypressPayrollTreasury(address(token), admin_, dispatcher_);

        address[] memory recipients = new address[](1);
        recipients[0] = address(0x301);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 1;

        vm.prank(stranger);
        try treasury.batchDisburse(recipients, amounts, bytes32("x")) {
            revert("expected NotDispatcher");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotDispatcher.selector)), "wrong error");
        }
        require(treasury.spentTotal() == 0, "spent total changed");
    }

    function testNonAdminCannotSetDispatcher() external {
        address admin_ = address(0xA15);
        address dispatcher_ = address(0xD21);
        address stranger = address(0xBAD2);

        MockToken token = new MockToken();
        CypressPayrollTreasury treasury = new CypressPayrollTreasury(address(token), admin_, dispatcher_);

        vm.prank(stranger);
        try treasury.setDispatcher(address(0xD22)) {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)), "wrong error");
        }
        require(treasury.dispatcher() == dispatcher_, "dispatcher changed");
    }

    function testLengthMismatchReverts() external {
        address admin_ = address(0xA16);
        address dispatcher_ = address(0xD23);

        MockToken token = new MockToken();
        CypressPayrollTreasury treasury = new CypressPayrollTreasury(address(token), admin_, dispatcher_);

        address[] memory recipients = new address[](2);
        recipients[0] = address(0x401);
        recipients[1] = address(0x402);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 5;

        vm.prank(dispatcher_);
        try treasury.batchDisburse(recipients, amounts, bytes32("len")) {
            revert("expected LengthMismatch");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LengthMismatch.selector)), "wrong error");
        }
        require(treasury.spentTotal() == 0, "spent total changed");
    }

    function testZeroRecipientReverts() external {
        address admin_ = address(0xA17);
        address dispatcher_ = address(0xD24);

        MockToken token = new MockToken();
        CypressPayrollTreasury treasury = new CypressPayrollTreasury(address(token), admin_, dispatcher_);
        token.mint(address(treasury), 100);

        address[] memory recipients = new address[](1);
        recipients[0] = address(0);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 5;

        vm.prank(dispatcher_);
        try treasury.batchDisburse(recipients, amounts, bytes32("zero-recipient")) {
            revert("expected ZeroAddress");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)), "wrong error");
        }
        require(treasury.spentTotal() == 0, "spent total changed");
    }

    function testZeroAmountReverts() external {
        address admin_ = address(0xA18);
        address dispatcher_ = address(0xD25);

        MockToken token = new MockToken();
        CypressPayrollTreasury treasury = new CypressPayrollTreasury(address(token), admin_, dispatcher_);
        token.mint(address(treasury), 100);

        address[] memory recipients = new address[](1);
        recipients[0] = address(0x501);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 0;

        vm.prank(dispatcher_);
        try treasury.batchDisburse(recipients, amounts, bytes32("zero-amount")) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "wrong error");
        }
        require(treasury.spentTotal() == 0, "spent total changed");
    }
}
