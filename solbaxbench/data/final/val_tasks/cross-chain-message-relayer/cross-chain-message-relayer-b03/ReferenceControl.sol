// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract SummitTierRelay is IContract {
    struct DomainConfig {
        address transmitter;
        uint64 tier1Limit;
        uint256 tier1Fee;
        uint64 tier2Limit;
        uint256 tier2Fee;
        uint256 tier3Fee;
    }

    address private _owner;
    uint256 private _collectedFees;
    mapping(uint32 => DomainConfig) private _configs;
    mapping(uint32 => uint64) private _relayCounts;
    mapping(address => uint256) private _refunds;
    mapping(bytes32 => bool) private _seen;

    constructor() {
        _owner = msg.sender;
    }

    function owner() external view override returns (address) {
        return _owner;
    }

    function setDomainConfig(
        uint32 sourceDomain,
        address transmitter,
        uint64 tier1Limit,
        uint256 tier1Fee,
        uint64 tier2Limit,
        uint256 tier2Fee,
        uint256 tier3Fee
    ) external override {
        if (msg.sender != _owner) revert NotOwner();
        if (transmitter == address(0)) revert ZeroAddress();
        if (tier1Limit == 0 || tier2Limit < tier1Limit) revert InvalidTierConfig();

        _configs[sourceDomain] = DomainConfig({
            transmitter: transmitter,
            tier1Limit: tier1Limit,
            tier1Fee: tier1Fee,
            tier2Limit: tier2Limit,
            tier2Fee: tier2Fee,
            tier3Fee: tier3Fee
        });

        emit DomainConfigured(sourceDomain, transmitter, tier1Limit, tier1Fee, tier2Limit, tier2Fee, tier3Fee);
    }

    function relayMessage(
        uint32 sourceDomain,
        bytes32 messageId,
        address target,
        bytes calldata data,
        address refundTo
    ) external payable override returns (bytes memory returnData) {
        DomainConfig memory cfg = _configs[sourceDomain];
        if (cfg.transmitter == address(0) || msg.sender != cfg.transmitter) {
            revert UnauthorizedTransmitter(sourceDomain, msg.sender);
        }
        if (target == address(0) || refundTo == address(0)) revert ZeroAddress();

        bytes32 relayKey = keccak256(abi.encode(sourceDomain, messageId));
        if (_seen[relayKey]) revert AlreadyRelayed(sourceDomain, messageId);

        uint256 fee = _feeForCount(cfg, _relayCounts[sourceDomain] + 1);
        if (msg.value < fee) revert InsufficientFee(fee, msg.value);

        _seen[relayKey] = true;
        _relayCounts[sourceDomain] += 1;
        _collectedFees += fee;

        uint256 refund = msg.value - fee;
        if (refund != 0) {
            (bool refundOk, ) = refundTo.call{value: refund}("");
            if (!refundOk) revert NativeTransferFailed();
        }

        (bool ok, bytes memory result) = target.call(data);
        if (!ok) revert TargetCallFailed();

        emit MessageRelayed(sourceDomain, messageId, target, refundTo, fee, refund);
        return result;
    }

    function withdrawRefund() external override {
        uint256 amount = _refunds[msg.sender];
        if (amount == 0) revert NoRefundAvailable();
        _refunds[msg.sender] = 0;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert NativeTransferFailed();
        emit RefundWithdrawn(msg.sender, amount);
    }

    function collectFees(address payable to, uint256 amount) external override {
        if (msg.sender != _owner) revert NotOwner();
        if (to == address(0)) revert ZeroAddress();
        uint256 available = _collectedFees;
        if (amount > available) revert FeeBalanceTooLow(amount, available);
        _collectedFees = available - amount;
        (bool ok, ) = to.call{value: amount}("");
        if (!ok) revert NativeTransferFailed();
        emit FeesCollected(to, amount);
    }

    function domainTransmitter(uint32 sourceDomain) external view override returns (address) {
        return _configs[sourceDomain].transmitter;
    }

    function relayCount(uint32 sourceDomain) external view override returns (uint64) {
        return _relayCounts[sourceDomain];
    }

    function quoteRelayFee(uint32 sourceDomain) external view override returns (uint256) {
        DomainConfig memory cfg = _configs[sourceDomain];
        if (cfg.transmitter == address(0)) {
            return 0;
        }
        return _feeForCount(cfg, _relayCounts[sourceDomain] + 1);
    }

    function refundBalance(address account) external view override returns (uint256) {
        return _refunds[account];
    }

    function collectedFees() external view override returns (uint256) {
        return _collectedFees;
    }

    function _feeForCount(DomainConfig memory cfg, uint64 countAfterRelay) private pure returns (uint256) {
        if (countAfterRelay <= cfg.tier1Limit) {
            return cfg.tier1Fee;
        }
        if (countAfterRelay <= cfg.tier2Limit) {
            return cfg.tier2Fee;
        }
        return cfg.tier3Fee;
    }
}
