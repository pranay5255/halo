// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {QuarryVolumeEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address msgSender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract QuarryVolumeEscrowFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant APPROVER_KEY = 0xA11CE;
    address private constant GUARDIAN = address(0x6A12);
    address private constant FEE_RECIPIENT = address(0xFEE1);
    address private constant ROGUE = address(0xBAD);
    uint256 private constant THRESHOLD = 4 ether;
    uint256 private constant APPROVED = 10 ether;

    struct Fixture {
        QuarryVolumeEscrow escrow;
        address approver;
        address payable recipient;
        uint256 deadline;
    }

    uint8 private sigV;
    bytes32 private sigR;
    bytes32 private sigS;

    event Deposited(address indexed account, uint256 amount);
    event Withdrawn(address indexed account, uint256 amount);
    event PauseUpdated(bool paused);
    event CancellationRecorded(address indexed approver, uint256 indexed nonce);
    event Settled(
        address indexed approver,
        address indexed recipient,
        uint256 indexed nonce,
        uint256 fillAmount,
        uint256 fee,
        uint256 filledTotal
    );

    function _fixture() private returns (Fixture memory f) {
        f.escrow = new QuarryVolumeEscrow(GUARDIAN, FEE_RECIPIENT, THRESHOLD);
        f.approver = vm.addr(APPROVER_KEY);
        f.recipient = payable(address(0xB0B));
        f.deadline = block.timestamp + 1 days;
        vm.deal(f.approver, 100 ether);
        vm.prank(f.approver);
        f.escrow.deposit{value: 40 ether}();
        vm.prank(GUARDIAN);
        f.escrow.setSettler(address(this), true);
    }

    function _sign(Fixture memory f, uint256 nonce) private {
        _signWithKey(f, nonce, APPROVER_KEY);
    }

    function _signWithKey(Fixture memory f, uint256 nonce, uint256 key) private {
        bytes32 digest = f.escrow.approvalDigest(
            f.approver,
            f.recipient,
            APPROVED,
            nonce,
            f.deadline
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        sigV = v;
        sigR = r;
        sigS = s;
    }

    function _settle(Fixture memory f, uint256 fillAmount, uint256 nonce) private {
        f.escrow.settle(
            f.approver,
            f.recipient,
            APPROVED,
            fillAmount,
            nonce,
            f.deadline,
            sigV,
            sigR,
            sigS
        );
    }

    function _checkReason(bytes memory reason, bytes4 expected) private pure {
        require(reason.length == 4, "expected custom error");
        require(
            keccak256(reason) == keccak256(abi.encodeWithSelector(expected)),
            "wrong custom error"
        );
    }

    function _expectSettleRevert(
        Fixture memory f,
        uint256 fillAmount,
        uint256 nonce,
        bytes4 expected
    ) private {
        try f.escrow.settle(
            f.approver,
            f.recipient,
            APPROVED,
            fillAmount,
            nonce,
            f.deadline,
            sigV,
            sigR,
            sigS
        ) {
            revert("expected settlement revert");
        } catch (bytes memory reason) {
            _checkReason(reason, expected);
        }
    }

    function _expectSettleRevertFrom(
        Fixture memory f,
        uint256 fillAmount,
        uint256 nonce,
        address caller,
        bytes4 expected
    ) private {
        vm.prank(caller);
        _expectSettleRevert(f, fillAmount, nonce, expected);
    }

    function _expectCancelRevertFrom(
        Fixture memory f,
        address caller,
        uint256 nonce,
        bytes4 expected
    ) private {
        vm.prank(caller);
        try f.escrow.cancelApproval(f.approver, nonce) {
            revert("expected cancellation revert");
        } catch (bytes memory reason) {
            _checkReason(reason, expected);
        }
    }

    function _expectChangedTerms(Fixture memory f, uint256 nonce) private {
        try f.escrow.settle(
            f.approver,
            f.recipient,
            APPROVED + 1 ether,
            1 ether,
            nonce,
            f.deadline,
            sigV,
            sigR,
            sigS
        ) {
            revert("expected ApprovalTermsChanged");
        } catch (bytes memory reason) {
            _checkReason(reason, IContract.ApprovalTermsChanged.selector);
        }
    }

    function testConfigurationDepositAndWithdrawal() external {
        Fixture memory f = _fixture();
        require(f.escrow.guardian() == GUARDIAN);
        require(f.escrow.feeRecipient() == FEE_RECIPIENT);
        require(f.escrow.volumeThreshold() == THRESHOLD);
        require(f.escrow.baseFeeBps() == 50);
        require(f.escrow.tierFeeBps() == 20);
        require(!f.escrow.isPaused());
        require(f.escrow.isSettlerAllowed(address(this)));
        require(f.escrow.escrowBalance(f.approver) == 40 ether);

        address depositor = address(0xCAFE);
        vm.deal(depositor, 2 ether);
        vm.prank(depositor);
        vm.expectEmit(true, false, false, true, address(f.escrow));
        emit Deposited(depositor, 2 ether);
        f.escrow.deposit{value: 2 ether}();
        require(f.escrow.escrowBalance(depositor) == 2 ether);

        uint256 balanceBefore = f.approver.balance;
        vm.prank(f.approver);
        vm.expectEmit(true, false, false, true, address(f.escrow));
        emit Withdrawn(f.approver, 5 ether);
        f.escrow.withdraw(5 ether);
        require(f.approver.balance == balanceBefore + 5 ether);
        require(f.escrow.escrowBalance(f.approver) == 35 ether);
    }

    function testTieredSettlementEmitsAndSplitsAccounts() external {
        Fixture memory f = _fixture();
        uint256 fee = f.escrow.quoteFee(f.approver, 5 ether);
        require(fee == 0.022 ether);
        _sign(f, 7);
        vm.expectEmit(true, true, true, true, address(f.escrow));
        emit Settled(f.approver, f.recipient, 7, 5 ether, fee, 5 ether);
        _settle(f, 5 ether, 7);

        require(f.recipient.balance == 5 ether - fee);
        require(FEE_RECIPIENT.balance == fee);
        require(f.escrow.escrowBalance(f.approver) == 35 ether);
        require(f.escrow.filledAmount(f.approver, 7) == 5 ether);
        require(f.escrow.settledVolume(f.approver) == 5 ether);
        require(f.escrow.approvalDeadline(f.approver, 7) == f.deadline);
        require(!f.escrow.isApprovalConsumed(f.approver, 7));
    }

    function testUnorderedNoncesAndPartialCompletion() external {
        Fixture memory f = _fixture();
        _sign(f, 259);
        _settle(f, 4 ether, 259);
        _settle(f, 6 ether, 259);
        require(f.escrow.filledAmount(f.approver, 259) == APPROVED);
        require(f.escrow.isApprovalConsumed(f.approver, 259));

        _sign(f, 3);
        _settle(f, 1 ether, 3);
        require(f.escrow.filledAmount(f.approver, 3) == 1 ether);
        require(!f.escrow.isApprovalConsumed(f.approver, 3));
        require(f.escrow.filledAmount(f.approver, 259) == APPROVED);
        require(f.escrow.settledVolume(f.approver) == 11 ether);
    }

    function testCancellationEmitsAndPreventsSettlement() external {
        Fixture memory f = _fixture();
        _sign(f, 11);
        _expectCancelRevertFrom(f, ROGUE, 11, IContract.OnlyApprover.selector);
        require(!f.escrow.isApprovalCancelled(f.approver, 11));

        vm.prank(f.approver);
        vm.expectEmit(true, true, false, false, address(f.escrow));
        emit CancellationRecorded(f.approver, 11);
        f.escrow.cancelApproval(f.approver, 11);
        require(f.escrow.isApprovalCancelled(f.approver, 11));

        _expectSettleRevert(f, 1 ether, 11, IContract.ApprovalCancelled.selector);
        _expectCancelRevertFrom(
            f,
            f.approver,
            11,
            IContract.ApprovalCancelled.selector
        );
        require(f.escrow.filledAmount(f.approver, 11) == 0);
    }

    function testGuardianControlsAndPause() external {
        Fixture memory f = _fixture();
        _sign(f, 5);

        vm.prank(ROGUE);
        try f.escrow.setPaused(true) {
            revert("expected OnlyGuardian");
        } catch (bytes memory reason) {
            _checkReason(reason, IContract.OnlyGuardian.selector);
        }
        vm.prank(ROGUE);
        try f.escrow.setSettler(address(0x1234), true) {
            revert("expected OnlyGuardian");
        } catch (bytes memory reason) {
            _checkReason(reason, IContract.OnlyGuardian.selector);
        }

        vm.prank(GUARDIAN);
        vm.expectEmit(false, false, false, true, address(f.escrow));
        emit PauseUpdated(true);
        f.escrow.setPaused(true);
        require(f.escrow.isPaused());
        _expectSettleRevert(f, 1 ether, 5, IContract.SettlementPaused.selector);

        vm.prank(GUARDIAN);
        f.escrow.setPaused(false);
        _settle(f, 1 ether, 5);
        require(f.escrow.settledVolume(f.approver) == 1 ether);
    }

    function testUnallowlistedCallerAndWrongSignerRevert() external {
        Fixture memory f = _fixture();
        _sign(f, 2);
        _expectSettleRevertFrom(
            f,
            1 ether,
            2,
            ROGUE,
            IContract.SettlerNotAllowed.selector
        );

        _signWithKey(f, 2, 0x999);
        _expectSettleRevert(f, 1 ether, 2, IContract.InvalidSignature.selector);
        require(f.escrow.filledAmount(f.approver, 2) == 0);
        require(f.escrow.escrowBalance(f.approver) == 40 ether);
    }

    function testOverfillChangedTermsAndConsumedApprovalRevert() external {
        Fixture memory f = _fixture();
        _sign(f, 21);
        _settle(f, 6 ether, 21);
        _expectSettleRevert(f, 5 ether, 21, IContract.FillExceedsApproval.selector);
        _expectChangedTerms(f, 21);

        _settle(f, 4 ether, 21);
        require(f.escrow.isApprovalConsumed(f.approver, 21));
        _expectSettleRevert(f, 1 ether, 21, IContract.ApprovalConsumed.selector);
        require(f.escrow.filledAmount(f.approver, 21) == APPROVED);
    }

    function testExpiredAndInsufficientEscrowRevert() external {
        Fixture memory f = _fixture();
        f.deadline = block.timestamp - 1;
        _sign(f, 30);
        _expectSettleRevert(f, 1 ether, 30, IContract.ApprovalExpired.selector);

        f.deadline = block.timestamp + 1 days;
        _sign(f, 31);
        vm.prank(f.approver);
        f.escrow.withdraw(35 ether);
        _expectSettleRevert(f, 6 ether, 31, IContract.InsufficientEscrow.selector);
        require(f.escrow.escrowBalance(f.approver) == 5 ether);
        require(f.escrow.filledAmount(f.approver, 31) == 0);
    }
}
