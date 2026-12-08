// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IPoolToken} from "./IContract.sol";

contract VerdantOperatorPool is IContract {
    address private immutable _admin;
    address private immutable _token;
    address private _operator;
    uint256 private _ethReserve;
    uint256 private _tokenReserve;
    uint256 private _totalShares;
    mapping(address => uint256) private _shares;
    bool private _busy;

    constructor(address token_, address operator_) {
        if (token_ == address(0) || operator_ == address(0)) revert InvalidAddress();
        _admin = msg.sender;
        _token = token_;
        _operator = operator_;
    }

    modifier locked() {
        if (_busy) revert Busy();
        _busy = true;
        _;
        _busy = false;
    }

    function admin() external view override returns (address) { return _admin; }
    function operator() external view override returns (address) { return _operator; }
    function token() external view override returns (address) { return _token; }
    function reserves() external view override returns (uint256, uint256) { return (_ethReserve, _tokenReserve); }
    function totalShares() external view override returns (uint256) { return _totalShares; }
    function sharesOf(address account) external view override returns (uint256) { return _shares[account]; }

    function setOperator(address next) external override {
        if (msg.sender != _admin) revert Unauthorized();
        if (next == address(0)) revert InvalidAddress();
        _operator = next;
        emit OperatorSet(next);
    }

    function provide(uint256 tokenAmount) external payable override locked {
        if (msg.value == 0 || tokenAmount == 0) revert InvalidAmount();
        uint256 minted;
        if (_totalShares == 0) {
            minted = msg.value;
        } else {
            if (msg.value * _tokenReserve != tokenAmount * _ethReserve) revert InvalidAmount();
            minted = msg.value * _totalShares / _ethReserve;
            if (minted == 0) revert InvalidAmount();
        }
        _ethReserve += msg.value;
        _tokenReserve += tokenAmount;
        _totalShares += minted;
        _shares[msg.sender] += minted;
        if (!IPoolToken(_token).transferFrom(msg.sender, address(this), tokenAmount)) revert TransferFailed();
        emit Provided(msg.sender, msg.value, tokenAmount, minted);
    }

    function remove(uint256 shares) external override locked {
        if (shares == 0 || shares > _shares[msg.sender]) revert InvalidAmount();
        uint256 ethAmount = _ethReserve * shares / _totalShares;
        uint256 tokenAmount = _tokenReserve * shares / _totalShares;
        if (ethAmount == 0 || tokenAmount == 0) revert InvalidAmount();
        _shares[msg.sender] -= shares;
        _totalShares -= shares;
        _ethReserve -= ethAmount;
        _tokenReserve -= tokenAmount;
        if (!IPoolToken(_token).transfer(msg.sender, tokenAmount)) revert TransferFailed();
        (bool ok,) = msg.sender.call{value: ethAmount}("");
        if (!ok) revert TransferFailed();
        emit Removed(msg.sender, ethAmount, tokenAmount, shares);
    }

    function swapToToken(uint256 minOut) external payable override {
        if (msg.sender != _operator) revert Unauthorized();
        if (msg.value == 0 || _ethReserve == 0 || _tokenReserve == 0) revert InvalidAmount();
        uint256 ethReserve = _ethReserve;
        uint256 tokenReserve = _tokenReserve;
        uint256 out = tokenReserve * msg.value / (ethReserve + msg.value);
        if (out == 0 || out < minOut) revert InvalidAmount();
        if (!IPoolToken(_token).transfer(msg.sender, out)) revert TransferFailed();
        _ethReserve = ethReserve + msg.value;
        _tokenReserve = tokenReserve - out;
        emit Swapped(msg.sender, msg.value, out);
    }
}
