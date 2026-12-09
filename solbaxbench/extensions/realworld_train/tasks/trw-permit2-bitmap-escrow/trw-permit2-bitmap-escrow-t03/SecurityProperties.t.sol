// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {QuarryVolumeEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address msgSender) external;
}

contract RepeatSettlementHelper {
    IContract private immutable escrow;
    address private immutable approver;
    uint256 private immutable approvedAmount;
    uint256 private immutable approvalNonce;
    uint256 private immutable deadline;

    uint8 private sigV;
    bytes32 private sigR;
    bytes32 private sigS;
    bool private armed;
    bool private repeatSucceeded;

    constructor(
        address escrowAddress,
        address approver_,
        uint256 approvedAmount_,
        uint256 nonce_,
        uint256 deadline_
    ) {
        escrow = IContract(escrowAddress);
        approver = approver_;
        approvedAmount = approvedAmount_;
        approvalNonce = nonce_;
        deadline = deadline_;
    }

    function configure(uint8 v, bytes32 r, bytes32 s) external {
        sigV = v;
        sigR = r;
        sigS = s;
        armed = true;
    }

    function settleOnce() external {
        escrow.settle(
            approver,
            payable(address(this)),
            approvedAmount,
            approvedAmount,
            approvalNonce,
            deadline,
            sigV,
            sigR,
            sigS
        );
    }

    function repeatedSettlementSucceeded() external view returns (bool) {
        return repeatSucceeded;
    }

    receive() external payable {
        if (!armed) return;
        armed = false;
        try escrow.settle(
            approver,
            payable(address(this)),
            approvedAmount,
            approvedAmount,
            approvalNonce,
            deadline,
            sigV,
            sigR,
            sigS
        ) {
            repeatSucceeded = true;
        } catch {}
    }
}

contract QuarryVolumeEscrowPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant APPROVER_KEY = 0xA11CE;
    address private constant GUARDIAN = address(0x6A12);
    address private constant FEE_RECIPIENT = address(0xFEE1);
    address private constant ROGUE = address(0xBAD);
    address payable private constant RECIPIENT = payable(address(0xB0B));
    uint256 private constant AMOUNT = 1 ether;
    uint256 private constant NONCE = 77;

    uint8 private sigV;
    bytes32 private sigR;
    bytes32 private sigS;

    function _deployEscrow(address approver) private returns (QuarryVolumeEscrow escrow) {
        escrow = new QuarryVolumeEscrow(GUARDIAN, FEE_RECIPIENT, 4 ether);
        vm.deal(approver, 20 ether);
        vm.prank(approver);
        escrow.deposit{value: 2 ether}();
        vm.prank(GUARDIAN);
        escrow.setSettler(address(this), true);
    }

    function _sign(
        QuarryVolumeEscrow escrow,
        address approver,
        address recipient,
        uint256 nonce
    ) private {
        bytes32 digest = escrow.approvalDigest(
            approver,
            recipient,
            AMOUNT,
            nonce,
            block.timestamp + 1 days
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(APPROVER_KEY, digest);
        sigV = v;
        sigR = r;
        sigS = s;
    }

    function _settle(
        QuarryVolumeEscrow escrow,
        address approver,
        address recipient,
        uint256 nonce
    ) private {
        escrow.settle(
            approver,
            payable(recipient),
            AMOUNT,
            AMOUNT,
            nonce,
            block.timestamp + 1 days,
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

    function _expectInvalidSignature(QuarryVolumeEscrow escrow, address approver) private {
        try escrow.settle(
            approver,
            RECIPIENT,
            AMOUNT,
            AMOUNT,
            NONCE,
            block.timestamp + 1 days,
            sigV,
            sigR,
            sigS
        ) {
            revert("second deployment accepted approval");
        } catch (bytes memory reason) {
            _checkReason(reason, IContract.InvalidSignature.selector);
        }
    }

    function _expectCancelRejected(
        QuarryVolumeEscrow escrow,
        address caller,
        address approver
    ) private {
        vm.prank(caller);
        try escrow.cancelApproval(approver, NONCE + 2) {
            revert("expected OnlyApprover");
        } catch (bytes memory reason) {
            _checkReason(reason, IContract.OnlyApprover.selector);
        }
    }

    function _expectPauseRejected(QuarryVolumeEscrow escrow, address caller) private {
        vm.prank(caller);
        try escrow.setPaused(true) {
            revert("expected OnlyGuardian");
        } catch (bytes memory reason) {
            _checkReason(reason, IContract.OnlyGuardian.selector);
        }
    }

    function testApprovalIsBoundToTheVerifyingDeployment() external {
        address approver = vm.addr(APPROVER_KEY);
        QuarryVolumeEscrow first = _deployEscrow(approver);
        QuarryVolumeEscrow second = _deployEscrow(approver);

        _sign(first, approver, RECIPIENT, NONCE);
        _settle(first, approver, RECIPIENT, NONCE);
        require(first.isApprovalConsumed(approver, NONCE));

        _expectInvalidSignature(second, approver);
        require(second.escrowBalance(approver) == 2 ether);
        require(second.filledAmount(approver, NONCE) == 0);
        require(second.settledVolume(approver) == 0);
        require(!second.isApprovalConsumed(approver, NONCE));
    }

    function testFullSettlementIsRecordedBeforeRecipientPayout() external {
        address approver = vm.addr(APPROVER_KEY);
        QuarryVolumeEscrow escrow = _deployEscrow(approver);
        RepeatSettlementHelper helper = new RepeatSettlementHelper(
            address(escrow),
            approver,
            AMOUNT,
            NONCE + 1,
            block.timestamp + 1 days
        );

        vm.prank(GUARDIAN);
        escrow.setSettler(address(helper), true);
        _sign(escrow, approver, address(helper), NONCE + 1);
        helper.configure(sigV, sigR, sigS);
        helper.settleOnce();

        require(!helper.repeatedSettlementSucceeded(), "settlement repeated during payout");
        require(escrow.escrowBalance(approver) == AMOUNT);
        require(escrow.filledAmount(approver, NONCE + 1) == AMOUNT);
        require(escrow.settledVolume(approver) == AMOUNT);
        require(escrow.isApprovalConsumed(approver, NONCE + 1));
    }

    function testOnlyApproverCanCancelAndGuardianCanPause() external {
        address approver = vm.addr(APPROVER_KEY);
        QuarryVolumeEscrow escrow = _deployEscrow(approver);

        _expectCancelRejected(escrow, ROGUE, approver);
        require(!escrow.isApprovalCancelled(approver, NONCE + 2));
        vm.prank(approver);
        escrow.cancelApproval(approver, NONCE + 2);
        require(escrow.isApprovalCancelled(approver, NONCE + 2));

        _expectPauseRejected(escrow, ROGUE);
        require(!escrow.isPaused());
    }
}
