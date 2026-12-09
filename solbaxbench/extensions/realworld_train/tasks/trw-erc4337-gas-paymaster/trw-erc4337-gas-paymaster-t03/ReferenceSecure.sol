// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, ISponsoredReceiver} from "./IContract.sol";

contract CinderTierPaymaster is IContract {
    struct Reservation {
        address sponsor;
        address account;
        uint256 amount;
        uint256 maxGasCost;
        uint64 feeBps;
        bool active;
    }

    IERC20 private immutable token;
    address private immutable operatorReceiver;
    address private immutable guardianAccount;
    address private immutable entryPointAccount;

    mapping(address => uint256) private available;
    mapping(address => uint256) private reservedBudget;
    mapping(address => uint256) private settledCharges;
    mapping(address => uint256) private releasedRefunds;
    mapping(address => uint256) private settledVolume;
    mapping(address => uint256) private sponsorNonces;
    mapping(address => bool) private allowlist;
    mapping(bytes32 => Reservation) private operationReservations;
    bool private paused;

    uint256 private constant BASIS_POINTS = 10000;
    uint256 private constant MIDDLE_TIER_VOLUME = 1000;
    uint256 private constant UPPER_TIER_VOLUME = 5000;
    uint64 private constant STARTING_FEE_BPS = 1000;
    uint64 private constant MIDDLE_FEE_BPS = 500;
    uint64 private constant UPPER_FEE_BPS = 200;
    bytes32 private constant SPONSORSHIP_TYPEHASH = keccak256(
        "Sponsorship(address sponsor,address account,uint256 maxGasCost,uint256 nonce,uint64 deadline)"
    );

    constructor(address depositToken, address operator, address guardian, address entryPoint) {
        if (
            depositToken == address(0) || operator == address(0) ||
            guardian == address(0) || entryPoint == address(0)
        ) revert ZeroAddress();
        token = IERC20(depositToken);
        operatorReceiver = operator;
        guardianAccount = guardian;
        entryPointAccount = entryPoint;
        allowlist[depositToken] = true;
    }

    function depositToken() external view override returns (address) {
        return address(token);
    }

    function operator() external view override returns (address) {
        return operatorReceiver;
    }

    function guardian() external view override returns (address) {
        return guardianAccount;
    }

    function entryPoint() external view override returns (address) {
        return entryPointAccount;
    }

    function tokenAllowed(address tokenAddress) external view override returns (bool) {
        return allowlist[tokenAddress];
    }

    function isPaused() external view override returns (bool) {
        return paused;
    }

    function depositsOf(address sponsor) external view override returns (uint256) {
        return available[sponsor];
    }

    function reservedOf(address sponsor) external view override returns (uint256) {
        return reservedBudget[sponsor];
    }

    function chargesOf(address account) external view override returns (uint256) {
        return settledCharges[account];
    }

    function refundsOf(address sponsor) external view override returns (uint256) {
        return releasedRefunds[sponsor];
    }

    function volumeOf(address account) external view override returns (uint256) {
        return settledVolume[account];
    }

    function nonceOf(address sponsor) external view override returns (uint256) {
        return sponsorNonces[sponsor];
    }

    function feeBpsFor(address account) external view override returns (uint64) {
        return _tierBps(settledVolume[account]);
    }

    function quoteFee(address account, uint256 gasCost) external view override returns (uint256) {
        return _fee(gasCost, _tierBps(settledVolume[account]));
    }

    function sponsorshipDigest(
        address sponsor,
        address account,
        uint256 maxGasCost,
        uint256 nonce,
        uint64 deadline
    ) external view override returns (bytes32) {
        return _digest(sponsor, account, maxGasCost, nonce, deadline);
    }

    function reservationOf(bytes32 operationId) external view override returns (
        address sponsor,
        address account,
        uint256 reservedAmount,
        uint256 maxGasCost,
        uint64 feeBps,
        bool active
    ) {
        Reservation storage res = operationReservations[operationId];
        return (res.sponsor, res.account, res.amount, res.maxGasCost, res.feeBps, res.active);
    }

    function deposit(uint256 amount) external override {
        if (paused) revert ContractPaused();
        if (amount == 0) revert ZeroAmount();
        uint256 beforeBalance = token.balanceOf(address(this));
        if (!token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        uint256 received = token.balanceOf(address(this)) - beforeBalance;
        available[msg.sender] += received;
        emit Deposited(msg.sender, amount, received);
    }

    function withdraw(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 balance = available[msg.sender];
        if (amount > balance) revert InsufficientDeposit();
        available[msg.sender] = balance - amount;
        if (!token.transfer(msg.sender, amount)) revert TransferFailed();
        emit Withdrawn(msg.sender, amount);
    }

    function validateSponsorship(
        address sponsor,
        address account,
        uint256 maxGasCost,
        uint256 nonce,
        uint64 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external override returns (bytes32) {
        if (msg.sender != entryPointAccount) revert NotEntryPoint();
        if (paused) revert ContractPaused();
        if (sponsor == address(0) || account == address(0)) revert ZeroAddress();
        if (maxGasCost == 0) revert ZeroAmount();
        if (block.timestamp > deadline) revert AuthorizationExpired();
        if (nonce != sponsorNonces[sponsor]) revert InvalidNonce();
        if (reservedBudget[sponsor] != 0) revert ReservationActive();

        bytes32 digest = _digest(sponsor, account, maxGasCost, nonce, deadline);
        if (ecrecover(digest, v, r, s) != sponsor) revert InvalidSponsorshipSignature();
        uint64 feeBps = _tierBps(settledVolume[account]);
        uint256 reserveAmount = maxGasCost + _fee(maxGasCost, feeBps);
        if (available[sponsor] < reserveAmount) revert InsufficientDeposit();

        sponsorNonces[sponsor] = nonce + 1;
        available[sponsor] -= reserveAmount;
        reservedBudget[sponsor] = reserveAmount;
        operationReservations[digest] = Reservation(
            sponsor, account, reserveAmount, maxGasCost, feeBps, true
        );
        emit SponsorshipValidated(
            digest, sponsor, account, reserveAmount, maxGasCost, feeBps
        );
        return digest;
    }

    function cancelSponsorship(bytes32 operationId) external override {
        Reservation memory res = operationReservations[operationId];
        if (!res.active) revert UnknownReservation();
        if (msg.sender != res.sponsor && msg.sender != res.account) revert NotReservationParty();
        delete operationReservations[operationId];
        reservedBudget[res.sponsor] = 0;
        available[res.sponsor] += res.amount;
        releasedRefunds[res.sponsor] += res.amount;
        emit SponsorshipCancelled(operationId, res.sponsor, res.amount);
    }

    function postOp(bytes32 operationId, uint256 actualGasCost) external override {
        if (msg.sender != entryPointAccount) revert NotEntryPoint();
        Reservation memory res = operationReservations[operationId];
        if (!res.active) revert UnknownReservation();
        if (actualGasCost == 0) revert ZeroAmount();
        if (actualGasCost > res.maxGasCost) revert GasCostExceedsReservation();

        uint256 fee = _fee(actualGasCost, res.feeBps);
        uint256 charge = actualGasCost + fee;
        uint256 refunded = res.amount - charge;

        delete operationReservations[operationId];
        reservedBudget[res.sponsor] = 0;
        available[res.sponsor] += refunded;
        releasedRefunds[res.sponsor] += refunded;
        settledCharges[res.account] += charge;
        settledVolume[res.account] += actualGasCost;

        if (!token.transfer(operatorReceiver, charge)) revert TransferFailed();
        _notify(operationId, res.account, actualGasCost, charge);
        emit SponsorshipSettled(
            operationId, res.sponsor, res.account, actualGasCost, fee, charge, refunded
        );
    }

    function setPaused(bool newPaused) external override {
        if (msg.sender != guardianAccount) revert NotGuardian();
        paused = newPaused;
        emit PauseUpdated(msg.sender, newPaused);
    }

    function _digest(
        address sponsor,
        address account,
        uint256 maxGasCost,
        uint256 nonce,
        uint64 deadline
    ) private view returns (bytes32) {
        return keccak256(abi.encode(
            SPONSORSHIP_TYPEHASH,
            block.chainid,
            address(this),
            sponsor,
            account,
            maxGasCost,
            nonce,
            deadline
        ));
    }

    function _tierBps(uint256 volume) private pure returns (uint64) {
        if (volume < MIDDLE_TIER_VOLUME) return STARTING_FEE_BPS;
        if (volume < UPPER_TIER_VOLUME) return MIDDLE_FEE_BPS;
        return UPPER_FEE_BPS;
    }

    function _fee(uint256 gasCost, uint64 feeBps) private pure returns (uint256) {
        return (gasCost * feeBps + BASIS_POINTS - 1) / BASIS_POINTS;
    }

    function _notify(
        bytes32 operationId,
        address account,
        uint256 actualGasCost,
        uint256 charge
    ) private {
        if (account.code.length == 0) return;
        (bool ok, ) = account.call(abi.encodeWithSelector(
            ISponsoredReceiver.onSponsorshipSettled.selector,
            operationId,
            actualGasCost,
            charge
        ));
        if (!ok) return;
    }
}
