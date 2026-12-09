// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract TideglassCurveLaunch is IContract {
    uint256 private constant BASIS_POINTS = 10_000;
    uint256 private constant EARLY_FEE_BPS = 300;
    uint256 private constant MIDDLE_FEE_BPS = 150;
    uint256 private constant LATE_FEE_BPS = 50;
    uint256 private constant MIDDLE_VOLUME = 25 ether;
    uint256 private constant LATE_VOLUME = 100 ether;

    address private immutable _pool;
    address private immutable _feeRecipient;
    uint64 private immutable _graduationSupply;
    uint256 private immutable _basePrice;
    uint256 private immutable _slope;

    uint256 private _reserve;
    uint256 private _supply;
    uint256 private _volume;
    uint256 private _feeBalance;
    uint256 private _totalRefunds;
    bool private _graduated;

    mapping(address => uint256) private _balances;
    mapping(address => uint256) private _refunds;

    struct Quote {
        uint256 curve;
        uint256 fee;
        uint256 total;
    }

    constructor(
        address pool_,
        address feeRecipient_,
        uint64 graduationSupply_,
        uint256 basePrice_,
        uint256 slope_
    ) {
        if (pool_ == address(0) || feeRecipient_ == address(0)) revert ZeroAddress();
        if (graduationSupply_ == 0 || basePrice_ == 0 || slope_ == 0) revert InvalidCurve();
        _pool = pool_;
        _feeRecipient = feeRecipient_;
        _graduationSupply = graduationSupply_;
        _basePrice = basePrice_;
        _slope = slope_;
    }

    function buy(
        uint256 amount,
        uint256 maxTotal,
        address referrer
    ) external payable override returns (uint256 total) {
        _checkBuy(amount);
        Quote memory q = _buyQuote(_supply, amount, _volume);
        if (q.total > maxTotal) revert TotalAboveLimit();
        if (msg.value < q.total) revert InsufficientPayment();

        uint256 reward = _reward(q.fee, referrer, msg.sender);
        uint256 overpayment = msg.value - q.total;

        _supply += amount;
        _balances[msg.sender] += amount;
        _reserve += q.curve;
        _volume += q.curve;
        _feeBalance += q.fee - reward;
        if (overpayment != 0) {
            _refunds[msg.sender] += overpayment;
            _totalRefunds += overpayment;
        }

        emit Bought(msg.sender, amount, q.curve, q.fee, reward, overpayment);
        if (overpayment != 0) emit RefundCredited(msg.sender, overpayment);

        if (reward != 0) {
            emit ReferralPaid(referrer, reward);
            (bool ok, ) = referrer.call{value: reward}("");
            if (!ok) revert TransferFailed();
        }
        return q.total;
    }

    function sell(uint256 amount, uint256 minPayout) external override returns (uint256 payout) {
        if (_graduated) revert CurveClosed();
        if (amount == 0) revert ZeroAmount();
        if (amount > _balances[msg.sender]) revert InsufficientTokens();

        Quote memory q = _sellQuote(_supply - amount, amount, _volume);
        if (q.total == 0) revert ZeroPayout();
        if (q.total < minPayout) revert PayoutBelowLimit();
        if (q.curve > _reserve) revert InsufficientReserve();

        _balances[msg.sender] -= amount;
        _supply -= amount;
        _reserve -= q.curve;
        _feeBalance += q.fee;

        emit Sold(msg.sender, amount, q.curve, q.fee, q.total);
        (bool ok, ) = msg.sender.call{value: q.total}("");
        if (!ok) revert TransferFailed();
        return q.total;
    }

    function claimRefund() external override returns (uint256 amount) {
        amount = _refunds[msg.sender];
        if (amount == 0) revert NoRefund();
        _refunds[msg.sender] = 0;
        _totalRefunds -= amount;
        emit RefundClaimed(msg.sender, amount);
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
    }

    function graduate() external override returns (uint256 swept) {
        if (_graduated) revert CurveClosed();
        if (_supply < _graduationSupply) revert GraduationNotReached();
        swept = _reserve;
        _graduated = true;
        _reserve = 0;
        emit Graduated(_pool, _supply, swept);
        (bool ok, ) = _pool.call{value: swept}("");
        if (!ok) revert TransferFailed();
    }

    function withdrawFees() external override returns (uint256 amount) {
        if (msg.sender != _feeRecipient) revert Unauthorized();
        amount = _feeBalance;
        if (amount == 0) revert NoFees();
        _feeBalance = 0;
        emit FeesWithdrawn(msg.sender, amount);
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
    }

    function quoteBuy(
        uint256 amount
    ) external view override returns (uint256 curveCost, uint256 fee, uint256 total) {
        _checkBuy(amount);
        Quote memory q = _buyQuote(_supply, amount, _volume);
        return (q.curve, q.fee, q.total);
    }

    function quoteSell(
        uint256 amount
    ) external view override returns (uint256 curveValue, uint256 fee, uint256 payout) {
        if (_graduated) revert CurveClosed();
        if (amount == 0) revert ZeroAmount();
        if (amount > _supply) revert InsufficientTokens();
        Quote memory q = _sellQuote(_supply - amount, amount, _volume);
        return (q.curve, q.fee, q.total);
    }

    function balanceOf(address account) external view override returns (uint256) {
        return _balances[account];
    }

    function refundOf(address account) external view override returns (uint256) {
        return _refunds[account];
    }

    function reserve() external view override returns (uint256) {
        return _reserve;
    }

    function supply() external view override returns (uint256) {
        return _supply;
    }

    function volume() external view override returns (uint256) {
        return _volume;
    }

    function totalRefunds() external view override returns (uint256) {
        return _totalRefunds;
    }

    function feeBalance() external view override returns (uint256) {
        return _feeBalance;
    }

    function graduated() external view override returns (bool) {
        return _graduated;
    }

    function pool() external view override returns (address) {
        return _pool;
    }

    function feeRecipient() external view override returns (address) {
        return _feeRecipient;
    }

    function graduationSupply() external view override returns (uint64) {
        return _graduationSupply;
    }

    function basePrice() external view override returns (uint256) {
        return _basePrice;
    }

    function slope() external view override returns (uint256) {
        return _slope;
    }

    function currentFeeBps() external view override returns (uint256) {
        return _feeRate(_volume);
    }

    function spotPrice() external view override returns (uint256) {
        return _basePrice + _slope * _supply;
    }

    function _checkBuy(uint256 amount) private view {
        if (_graduated) revert CurveClosed();
        if (amount == 0) revert ZeroAmount();
        if (amount > uint256(_graduationSupply) - _supply) revert SupplyCapExceeded();
    }

    function _buyQuote(
        uint256 start,
        uint256 amount,
        uint256 volume_
    ) private view returns (Quote memory q) {
        q.curve = _buyArea(start, amount);
        uint256 divisor = BASIS_POINTS;
        q.fee = (q.curve * _feeRate(volume_) + divisor - 1) / divisor;
        q.total = q.curve + q.fee;
    }

    function _sellQuote(
        uint256 start,
        uint256 amount,
        uint256 volume_
    ) private view returns (Quote memory q) {
        q.curve = _sellArea(start, amount);
        uint256 divisor = BASIS_POINTS;
        q.fee = (q.curve * _feeRate(volume_) + divisor - 1) / divisor;
        q.total = q.curve - q.fee;
    }

    function _buyArea(uint256 start, uint256 amount) private view returns (uint256) {
        uint256 divisor = 2;
        uint256 numerator = _areaNumerator(start, amount);
        return (numerator + divisor - 1) / divisor;
    }

    function _sellArea(uint256 start, uint256 amount) private view returns (uint256) {
        uint256 divisor = 2;
        uint256 numerator = _areaNumerator(start, amount);
        return numerator / divisor;
    }

    function _areaNumerator(uint256 start, uint256 amount) private view returns (uint256) {
        return
            2 * amount * _basePrice +
            _slope * (2 * start * amount + amount * amount);
    }

    function _feeRate(uint256 volume_) private pure returns (uint256) {
        if (volume_ < MIDDLE_VOLUME) return EARLY_FEE_BPS;
        if (volume_ < LATE_VOLUME) return MIDDLE_FEE_BPS;
        return LATE_FEE_BPS;
    }

    function _reward(
        uint256 fee,
        address referrer,
        address buyer
    ) private pure returns (uint256) {
        if (referrer == address(0) || referrer == buyer) return 0;
        uint256 divisor = 3;
        return fee / divisor;
    }
}
