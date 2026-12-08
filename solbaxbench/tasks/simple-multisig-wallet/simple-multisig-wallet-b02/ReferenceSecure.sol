// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract OrioleConsensusWallet is IContract {
    struct Item { address payable recipient; uint256 amount; uint256 count; bool executed; }
    mapping(address => bool) private members;
    mapping(uint256 => Item) private items;
    mapping(uint256 => mapping(address => bool)) private votes;
    uint256 private immutable required;
    uint256 private sequence;

    constructor(address[] memory accounts, uint256 minimum) {
        if (accounts.length == 0 || minimum == 0 || minimum > accounts.length) revert BadConfiguration();
        for (uint256 i; i < accounts.length; ++i) {
            address account = accounts[i];
            if (account == address(0) || members[account]) revert BadConfiguration();
            members[account] = true;
        }
        required = minimum;
    }

    function signer(address account) external view override returns (bool) { return members[account]; }
    function threshold() external view override returns (uint256) { return required; }
    function nextId() external view override returns (uint256) { return sequence; }
    function fund() external payable override {}

    function propose(address payable recipient, uint256 amount) external override returns (uint256 id) {
        if (!members[msg.sender]) revert NotSigner();
        if (recipient == address(0)) revert BadRecipient();
        id = sequence++;
        items[id] = Item(recipient, amount, 0, false);
        emit Proposed(id, msg.sender, recipient, amount);
    }

    function request(uint256 id) external view override returns (address recipient, uint256 amount, uint256 count, bool executed) {
        if (id >= sequence) revert UnknownRequest();
        Item storage item = items[id];
        return (item.recipient, item.amount, item.count, item.executed);
    }

    function approvalDigest(uint256 id) external view override returns (bytes32) { return digest(id); }

    function digest(uint256 id) private view returns (bytes32) {
        if (id >= sequence) revert UnknownRequest();
        Item storage item = items[id];
        bytes32 body = keccak256(abi.encode(block.chainid, address(this), id, item.recipient, item.amount));
        return keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", body));
    }

    function approve(uint256 id, uint8 v, bytes32 r, bytes32 s) external override {
        bytes32 message = digest(id);
        Item storage item = items[id];
        if (item.executed) revert AlreadyExecuted();
        if ((v != 27 && v != 28) || uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) revert InvalidSignature();
        address account = ecrecover(message, v, r, s);
        if (account == address(0) || !members[account]) revert InvalidSignature();
        if (votes[id][account]) revert DuplicateApproval();
        votes[id][account] = true;
        ++item.count;
        emit Approved(id, account, item.count);
    }

    function approved(uint256 id, address account) external view override returns (bool) {
        if (id >= sequence) revert UnknownRequest();
        return votes[id][account];
    }

    function execute(uint256 id) external override {
        if (id >= sequence) revert UnknownRequest();
        Item storage item = items[id];
        if (item.executed) revert AlreadyExecuted();
        if (item.count < required) revert InsufficientApprovals();
        item.executed = true;
        (bool ok,) = item.recipient.call{value: item.amount}("");
        if (!ok) revert TransferFailed();
        emit Executed(id, item.recipient, item.amount);
    }
}
