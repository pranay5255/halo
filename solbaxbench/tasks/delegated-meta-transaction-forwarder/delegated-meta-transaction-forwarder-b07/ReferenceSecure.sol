// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract PinnacleMilestoneForwarder is IContract {
    struct Deposit {
        address depositor;
        address beneficiary;
        uint256 amount;
        bool met;
    }

    bytes32 private constant RELEASE_TYPEHASH = keccak256("Release(bytes32 milestoneId,address beneficiary,uint256 amount,uint256 deadline,uint256 nonce)");

    address private immutable ownerAccount;
    address private recorderAccount;
    bytes32 private immutable domainSeparatorValue;
    mapping(bytes32 => Deposit) private deposits;
    mapping(address => mapping(uint256 => bool)) private usedNonces;

    constructor() {
        ownerAccount = msg.sender;
        domainSeparatorValue = keccak256(abi.encode(
            keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
            keccak256(bytes("PinnacleMilestoneForwarder")),
            keccak256(bytes("1")),
            block.chainid,
            address(this)
        ));
    }

    function owner() external view override returns (address) {
        return ownerAccount;
    }

    function recorder() external view override returns (address) {
        return recorderAccount;
    }

    function setRecorder(address account) external override {
        if (msg.sender != ownerAccount) revert NotOwner();
        recorderAccount = account;
        emit RecorderUpdated(account);
    }

    function depositMilestone(bytes32 milestoneId, address beneficiary) external payable override {
        if (msg.value == 0) revert ZeroAmount();
        if (deposits[milestoneId].depositor != address(0)) revert MilestoneExists();
        if (beneficiary == address(0)) revert InvalidBeneficiary();
        deposits[milestoneId] = Deposit({depositor: msg.sender, beneficiary: beneficiary, amount: msg.value, met: false});
        emit MilestoneFunded(milestoneId, msg.sender, beneficiary, msg.value);
    }

    function markMilestoneMet(bytes32 milestoneId) external override {
        if (msg.sender != recorderAccount) revert NotRecorder();
        Deposit storage dep = deposits[milestoneId];
        if (dep.depositor == address(0)) revert UnknownMilestone();
        if (dep.met) revert AlreadyMet();
        dep.met = true;
        emit MilestoneMarked(milestoneId, msg.sender);
    }

    function release(bytes32 milestoneId, address payable beneficiary, uint256 amount, uint256 deadline, uint256 nonce, uint8 v, bytes32 r, bytes32 s) external override {
        Deposit storage dep = deposits[milestoneId];
        if (dep.depositor == address(0)) revert UnknownMilestone();
        if (!dep.met) revert MilestoneNotMet();
        if (beneficiary != dep.beneficiary) revert BeneficiaryMismatch();
        if (amount == 0) revert ZeroAmount();
        if (amount > dep.amount) revert InsufficientDeposit();
        if (block.timestamp > deadline) revert ExpiredRequest();

        bytes32 structHash = keccak256(abi.encode(RELEASE_TYPEHASH, milestoneId, beneficiary, amount, deadline, nonce));
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", domainSeparatorValue, structHash));
        address signer = ecrecover(digest, v, r, s);
        if (signer == address(0) || signer != dep.depositor) revert InvalidSignature();
        if (usedNonces[signer][nonce]) revert NonceAlreadyUsed();

        usedNonces[signer][nonce] = true;
        dep.amount -= amount;
        (bool ok, ) = beneficiary.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit FundsReleased(milestoneId, beneficiary, amount, msg.sender);
    }

    function depositOf(bytes32 milestoneId) external view override returns (address depositor, address beneficiary, uint256 amount, bool met) {
        Deposit storage dep = deposits[milestoneId];
        return (dep.depositor, dep.beneficiary, dep.amount, dep.met);
    }

    function nonceUsed(address signer, uint256 nonce) external view override returns (bool) {
        return usedNonces[signer][nonce];
    }
}
