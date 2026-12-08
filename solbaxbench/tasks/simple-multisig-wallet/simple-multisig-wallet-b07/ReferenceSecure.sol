// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract SequoiaQuorumConverter is IContract {
    struct Item { uint256 amount; uint256 minimum; uint256 count; bool done; }
    address[] private membersList;
    mapping(uint256 => mapping(address => bool)) private votes;
    Item[] private items;
    uint256 private immutable quorum;
    address private immutable assetIn;
    address private immutable assetOut;
    address private immutable oracle;
    address private immutable counterparty;

    constructor(address[] memory members, uint256 required, address tokenIn, address tokenOut, address priceFeed, address exchange) {
        if (members.length == 0 || required == 0 || required > members.length || tokenIn == address(0) || tokenOut == address(0) || tokenIn == tokenOut || priceFeed == address(0) || exchange == address(0)) revert InvalidConfig();
        for (uint256 i; i < members.length; ++i) {
            if (members[i] == address(0) || containsSigner(members[i])) revert InvalidConfig();
            membersList.push(members[i]);
        }
        quorum = required;
        assetIn = tokenIn;
        assetOut = tokenOut;
        oracle = priceFeed;
        counterparty = exchange;
    }
    function containsSigner(address account) private view returns (bool) {
        for (uint256 i; i < membersList.length; ++i) {
            if (account == membersList[i]) return true;
        }
        return false;
    }
    function callerIsSigner() private view returns (bool) {
        for (uint256 i; i < membersList.length; ++i) {
            if (msg.sender == membersList[i]) return true;
        }
        return false;
    }
    function isSigner(address account) external view override returns (bool) { return containsSigner(account); }
    function threshold() external view override returns (uint256) { return quorum; }
    function inputToken() external view override returns (address) { return assetIn; }
    function outputToken() external view override returns (address) { return assetOut; }
    function feed() external view override returns (address) { return oracle; }
    function venue() external view override returns (address) { return counterparty; }
    function proposalCount() external view override returns (uint256) { return items.length; }
    function proposal(uint256 id) external view override returns (uint256 amount, uint256 minOutput, uint256 approvals, bool executed) {
        if (id >= items.length) revert UnknownProposal();
        Item storage p = items[id];
        return (p.amount, p.minimum, p.count, p.done);
    }
    function approved(uint256 id, address account) external view override returns (bool) {
        if (id >= items.length) revert UnknownProposal();
        return votes[id][account];
    }
    function propose(uint256 amount, uint256 minOutput) external override returns (uint256 id) {
        if (!callerIsSigner()) revert NotSigner();
        if (amount == 0) revert ZeroAmount();
        id = items.length;
        items.push(Item(amount, minOutput, 0, false));
        emit Proposed(id, msg.sender, amount, minOutput);
    }
    function approve(uint256 id) external override {
        if (!callerIsSigner()) revert NotSigner();
        if (id >= items.length) revert UnknownProposal();
        Item storage p = items[id];
        if (p.done) revert AlreadyExecuted();
        if (votes[id][msg.sender]) revert AlreadyApproved();
        votes[id][msg.sender] = true;
        ++p.count;
        emit Approved(id, msg.sender, p.count);
    }
    function execute(uint256 id) external override {
        if (id >= items.length) revert UnknownProposal();
        Item storage p = items[id];
        if (p.done) revert AlreadyExecuted();
        if (p.count < quorum) revert InsufficientApprovals();
        uint256 rate = IPriceFeed(oracle).price();
        if (rate == 0) revert InvalidPrice();
        uint256 result = p.amount * rate / 1e18;
        if (result == 0 || result < p.minimum) revert OutputTooSmall();
        p.done = true;
        if (!IERC20(assetIn).transfer(counterparty, p.amount)) revert TokenTransferFailed();
        if (!IERC20(assetOut).transferFrom(counterparty, address(this), result)) revert TokenTransferFailed();
        emit Executed(id, p.amount, result);
    }
}
