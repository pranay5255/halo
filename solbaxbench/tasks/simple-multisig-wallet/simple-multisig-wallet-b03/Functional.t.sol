// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CypressTierMultisig} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract PayableReceiver {
    uint256 public calls;
    uint256 public lastNumber;
    uint256 public received;

    receive() external payable {
        received += msg.value;
    }

    function note(uint256 number) external payable {
        calls += 1;
        lastNumber = number;
        received += msg.value;
    }
}

contract CypressTierMultisigFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposit(address indexed from, uint256 amount);
    event FeeCollectorUpdated(address indexed collector);
    event FeeScheduleUpdated(uint256 firstBreakpoint, uint256 secondBreakpoint, uint256 firstFeeBps, uint256 secondFeeBps, uint256 thirdFeeBps);
    event TransactionSubmitted(uint256 indexed txId, address indexed proposer, address indexed to, uint256 value, bytes data);
    event TransactionApproved(uint256 indexed txId, address indexed signer, uint256 approvals);
    event TransactionExecuted(uint256 indexed txId, address indexed executor, address indexed to, uint256 grossValue, uint256 feePaid);

    function _deploy() private returns (CypressTierMultisig wallet, address signer1, address signer2, address signer3, address collector) {
        signer1 = address(0xA11CE1);
        signer2 = address(0xB22CE2);
        signer3 = address(0xC33CE3);
        collector = address(0xFEE123);
        address[] memory signers = new address[](3);
        signers[0] = signer1;
        signers[1] = signer2;
        signers[2] = signer3;
        wallet = new CypressTierMultisig(signers, 2, collector, 5 ether, 10 ether, 500, 200, 100);
    }

    function testDepositEmitsAndTracksBalance() external {
        (CypressTierMultisig wallet, , , , ) = _deploy();
        vm.deal(address(this), 4 ether);

        vm.expectEmit(true, false, false, true, address(wallet));
        emit Deposit(address(this), 3 ether);
        wallet.deposit{value: 3 ether}();

        require(wallet.walletBalance() == 3 ether, "wallet balance mismatch");
        require(address(wallet).balance == 3 ether, "native balance mismatch");
    }

    function testSignerCanSubmitAndApproveTransactionWithEvents() external {
        (CypressTierMultisig wallet, address signer1, address signer2, , ) = _deploy();
        PayableReceiver receiver = new PayableReceiver();
        bytes memory data = abi.encodeWithSignature("note(uint256)", 77);

        vm.prank(signer1);
        vm.expectEmit(true, true, true, true, address(wallet));
        emit TransactionSubmitted(0, signer1, address(receiver), 1 ether, data);
        uint256 txId = wallet.submitTransaction(address(receiver), 1 ether, data);
        require(txId == 0, "bad tx id");

        vm.prank(signer2);
        vm.expectEmit(true, true, false, true, address(wallet));
        emit TransactionApproved(0, signer2, 1);
        wallet.approveTransaction(0);

        (address to, uint256 value, bytes memory storedData, uint256 approvals, bool executed) = wallet.getTransaction(0);
        require(to == address(receiver), "bad target");
        require(value == 1 ether, "bad value");
        require(keccak256(storedData) == keccak256(data), "bad data");
        require(approvals == 1, "bad approvals");
        require(!executed, "should not be executed");
        require(wallet.approvedBy(0, signer2), "approval not tracked");
    }

    function testThresholdExecutionPaysTierOneFee() external {
        (CypressTierMultisig wallet, address signer1, address signer2, address signer3, address collector) = _deploy();
        PayableReceiver receiver = new PayableReceiver();
        bytes memory data = abi.encodeWithSignature("note(uint256)", 9);
        vm.deal(address(this), 5 ether);
        wallet.deposit{value: 5 ether}();

        vm.prank(signer1);
        wallet.submitTransaction(address(receiver), 2 ether, data);
        vm.prank(signer1);
        wallet.approveTransaction(0);
        vm.prank(signer2);
        wallet.approveTransaction(0);

        uint256 expectedFee = (2 ether * 500) / 10_000;
        uint256 expectedPayout = 2 ether - expectedFee;

        vm.prank(signer3);
        vm.expectEmit(true, true, true, true, address(wallet));
        emit TransactionExecuted(0, signer3, address(receiver), 2 ether, expectedFee);
        wallet.executeTransaction(0);

        require(receiver.received() == expectedPayout, "receiver payout mismatch");
        require(collector.balance == expectedFee, "collector fee mismatch");
        require(wallet.cumulativeVolume() == 2 ether, "volume mismatch");
        require(wallet.walletBalance() == 3 ether, "remaining balance mismatch");
        require(receiver.calls() == 1, "receiver call missing");
        require(receiver.lastNumber() == 9, "receiver arg mismatch");
    }

    function testFeeTierDropsAfterVolumeBreakpoint() external {
        (CypressTierMultisig wallet, address signer1, address signer2, address signer3, address collector) = _deploy();
        PayableReceiver receiver = new PayableReceiver();
        vm.deal(address(this), 10 ether);
        wallet.deposit{value: 10 ether}();

        vm.prank(signer1);
        wallet.submitTransaction(address(receiver), 5 ether, "");
        vm.prank(signer1);
        wallet.approveTransaction(0);
        vm.prank(signer2);
        wallet.approveTransaction(0);
        vm.prank(signer3);
        wallet.executeTransaction(0);

        require(wallet.cumulativeVolume() == 5 ether, "first volume mismatch");
        require(wallet.currentFeeBps() == 200, "tier two should be active");
        require(collector.balance == (5 ether * 500) / 10_000, "first fee mismatch");

        vm.prank(signer2);
        wallet.submitTransaction(address(receiver), 1 ether, "");
        vm.prank(signer1);
        wallet.approveTransaction(1);
        vm.prank(signer2);
        wallet.approveTransaction(1);
        vm.prank(signer3);
        wallet.executeTransaction(1);

        uint256 expectedTotalFee = (5 ether * 500) / 10_000 + (1 ether * 200) / 10_000;
        require(collector.balance == expectedTotalFee, "tier two fee not used");
        require(wallet.cumulativeVolume() == 6 ether, "second volume mismatch");
    }

    function testAdminCanUpdateFeeCollectorAndSchedule() external {
        (CypressTierMultisig wallet, , , , ) = _deploy();
        address newCollector = address(0xABCD1);

        vm.expectEmit(true, false, false, true, address(wallet));
        emit FeeCollectorUpdated(newCollector);
        wallet.setFeeCollector(newCollector);
        require(wallet.feeCollector() == newCollector, "collector not updated");

        vm.expectEmit(false, false, false, true, address(wallet));
        emit FeeScheduleUpdated(1 ether, 4 ether, 900, 400, 50);
        wallet.setFeeSchedule(1 ether, 4 ether, 900, 400, 50);
        require(wallet.currentFeeBps() == 900, "schedule not updated");
    }

    function testNonSignerSubmitReverts() external {
        (CypressTierMultisig wallet, , , , ) = _deploy();
        vm.prank(address(0xDEAD1));
        try wallet.submitTransaction(address(0xBEEF1), 1 ether, "") returns (uint256) {
            revert("expected NotSigner");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotSigner.selector)), "wrong error");
        }
    }

    function testDuplicateApprovalAndEarlyExecutionRevert() external {
        (CypressTierMultisig wallet, address signer1, address signer2, , ) = _deploy();
        PayableReceiver receiver = new PayableReceiver();
        vm.deal(address(this), 2 ether);
        wallet.deposit{value: 2 ether}();

        vm.prank(signer1);
        wallet.submitTransaction(address(receiver), 1 ether, "");
        vm.prank(signer1);
        wallet.approveTransaction(0);

        vm.prank(signer1);
        try wallet.approveTransaction(0) {
            revert("expected AlreadyApproved");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyApproved.selector)), "wrong duplicate error");
        }

        vm.prank(signer2);
        try wallet.executeTransaction(0) {
            revert("expected ThresholdNotMet");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ThresholdNotMet.selector)), "wrong threshold error");
        }
    }

    function testZeroDepositAndInvalidAdminUpdateRevert() external {
        (CypressTierMultisig wallet, , , , ) = _deploy();

        try wallet.deposit{value: 0}() {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "wrong zero deposit error");
        }

        try wallet.setFeeCollector(address(0)) {
            revert("expected ZeroAddress");
        } catch (bytes memory reasonTwo) {
            require(keccak256(reasonTwo) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)), "wrong zero collector error");
        }
    }
}
