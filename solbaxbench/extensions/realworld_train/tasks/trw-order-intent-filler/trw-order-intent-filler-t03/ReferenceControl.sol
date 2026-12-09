// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract FernhollowIntentFiller is IContract {
    uint256 private constant BOND_REQUIREMENT = 1 ether;
    bytes32 private constant HALF_ORDER = 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0;

    address private immutable inputToken_;
    address private immutable outputToken_;
    address private immutable maker_;
    uint256 private immutable tierStep_;

    mapping(address => uint256) private bondOf_;
    mapping(bytes32 => uint256) private filledInput_;
    mapping(bytes32 => uint64) private orderDeadline_;
    mapping(address => uint256) private fillerVolume_;
    uint256 private totalFees_;

    constructor(address inputTokenArg, address outputTokenArg, address makerArg, uint256 tierStepArg) {
        if (inputTokenArg == address(0) || outputTokenArg == address(0) || makerArg == address(0)) {
            revert ZeroAddress();
        }
        if (tierStepArg == 0) revert ZeroAmount();
        inputToken_ = inputTokenArg;
        outputToken_ = outputTokenArg;
        maker_ = makerArg;
        tierStep_ = tierStepArg;
    }

    function inputToken() external view override returns (address) {
        return inputToken_;
    }

    function outputToken() external view override returns (address) {
        return outputToken_;
    }

    function maker() external view override returns (address) {
        return maker_;
    }

    function tierStep() external view override returns (uint256) {
        return tierStep_;
    }

    function bondRequirement() external view override returns (uint256) {
        return BOND_REQUIREMENT;
    }

    function bondOf(address filler) external view override returns (uint256) {
        return bondOf_[filler];
    }

    function filledInput(bytes32 digest) external view override returns (uint256) {
        return filledInput_[digest];
    }

    function orderDeadline(bytes32 digest) external view override returns (uint64) {
        return orderDeadline_[digest];
    }

    function fillerVolume(address filler) external view override returns (uint256) {
        return fillerVolume_[filler];
    }

    function totalFeesAccrued() external view override returns (uint256) {
        return totalFees_;
    }

    function feeTierBps(address filler) external view override returns (uint256) {
        return _tierBps(fillerVolume_[filler]);
    }

    function depositOutput(uint256 amount) external override {
        if (msg.sender != maker_) revert NotMaker();
        if (amount == 0) revert ZeroAmount();
        if (!IERC20(outputToken_).transferFrom(msg.sender, address(this), amount)) {
            revert InputTransferFailed();
        }
        emit OutputDeposited(amount);
    }

    function bond() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        bondOf_[msg.sender] += msg.value;
        emit BondPosted(msg.sender, msg.value);
    }

    function unbond() external override {
        uint256 amount = bondOf_[msg.sender];
        if (amount == 0) revert ZeroAmount();
        bondOf_[msg.sender] = 0;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit BondReleased(msg.sender, amount);
    }

    function fill(
        uint256 inputAmount,
        uint256 outputAmount,
        uint256 nonce,
        uint64 deadline,
        uint256 fillInput,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external override {
        address filler = msg.sender;
        if (block.timestamp > deadline) revert OrderExpired();
        if (fillInput == 0) revert ZeroAmount();
        if (bondOf_[filler] < BOND_REQUIREMENT) revert BondTooSmall();
        bytes32 digest = keccak256(
            abi.encode(
                block.chainid,
                address(this),
                maker_,
                inputToken_,
                outputToken_,
                inputAmount,
                outputAmount,
                nonce,
                deadline
            )
        );
        _verify(digest, v, r, s);
        if (filledInput_[digest] == 0) {
            orderDeadline_[digest] = deadline;
        }
        if (filledInput_[digest] + fillInput > inputAmount) revert Overfill();
        uint256 received = _takeInput(filler, fillInput);
        if (received == 0) {
            _slash(filler, digest);
            return;
        }
        filledInput_[digest] += received;
        _payout(filler, digest, fillInput, inputAmount, outputAmount);
    }

    function _verify(bytes32 digest, uint8 v, bytes32 r, bytes32 s) private view {
        if (v != 27 && v != 28) revert InvalidSignature();
        if (uint256(s) > uint256(HALF_ORDER)) revert InvalidSignature();
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        address signer = ecrecover(ethSigned, v, r, s);
        if (signer == address(0) || signer != maker_) revert InvalidSignature();
    }

    function _takeInput(address filler, uint256 amount) private returns (uint256) {
        IERC20 token = IERC20(inputToken_);
        uint256 before = token.balanceOf(address(this));
        if (!token.transferFrom(filler, address(this), amount)) revert InputTransferFailed();
        return token.balanceOf(address(this)) - before;
    }

    function _slash(address filler, bytes32 digest) private {
        uint256 amount = bondOf_[filler];
        bondOf_[filler] = 0;
        (bool ok, ) = maker_.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit SettlementFailed(digest, filler, amount);
    }

    function _tierBps(uint256 volume) private view returns (uint256) {
        if (volume >= tierStep_ * 2) return 5;
        if (volume >= tierStep_) return 15;
        return 30;
    }

    function _payout(
        address filler,
        bytes32 digest,
        uint256 basis,
        uint256 inputAmount,
        uint256 outputAmount
    ) private {
        uint256 feeBps = _tierBps(fillerVolume_[filler]);
        fillerVolume_[filler] += basis;
        uint256 gross = (basis * outputAmount) / inputAmount;
        uint256 fee = (gross * feeBps) / 10000;
        uint256 payout = gross - fee;
        totalFees_ += fee;
        IERC20 out = IERC20(outputToken_);
        if (out.balanceOf(address(this)) < payout) revert InsufficientReserve();
        if (!out.transfer(filler, payout)) revert OutputTransferFailed();
        emit OrderFilled(digest, filler, basis, payout, fee);
    }
}
