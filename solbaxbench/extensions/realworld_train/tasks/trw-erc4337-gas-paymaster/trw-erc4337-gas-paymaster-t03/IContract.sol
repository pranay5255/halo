// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface ISponsoredReceiver {
    function onSponsorshipSettled(bytes32 operationId, uint256 actualGasCost, uint256 charge) external;
}

interface IContract {
    error ZeroAddress();
    error ZeroAmount();
    error TransferFailed();
    error InsufficientDeposit();
    error ContractPaused();
    error NotGuardian();
    error NotEntryPoint();
    error AuthorizationExpired();
    error InvalidNonce();
    error InvalidSponsorshipSignature();
    error ReservationActive();
    error UnknownReservation();
    error NotReservationParty();
    error GasCostExceedsReservation();

    event Deposited(address indexed sponsor, uint256 requested, uint256 credited);
    event Withdrawn(address indexed sponsor, uint256 amount);
    event SponsorshipValidated(
        bytes32 indexed operationId,
        address indexed sponsor,
        address indexed account,
        uint256 reservedAmount,
        uint256 maxGasCost,
        uint64 feeBps
    );
    event SponsorshipCancelled(bytes32 indexed operationId, address indexed sponsor, uint256 amount);
    event SponsorshipSettled(
        bytes32 indexed operationId,
        address indexed sponsor,
        address indexed account,
        uint256 actualGasCost,
        uint256 fee,
        uint256 charge,
        uint256 refunded
    );
    event PauseUpdated(address indexed guardian, bool paused);

    function depositToken() external view returns (address);
    function operator() external view returns (address);
    function guardian() external view returns (address);
    function entryPoint() external view returns (address);
    function tokenAllowed(address tokenAddress) external view returns (bool);
    function isPaused() external view returns (bool);
    function depositsOf(address sponsor) external view returns (uint256);
    function reservedOf(address sponsor) external view returns (uint256);
    function chargesOf(address account) external view returns (uint256);
    function refundsOf(address sponsor) external view returns (uint256);
    function volumeOf(address account) external view returns (uint256);
    function nonceOf(address sponsor) external view returns (uint256);
    function feeBpsFor(address account) external view returns (uint64);
    function quoteFee(address account, uint256 gasCost) external view returns (uint256);
    function sponsorshipDigest(
        address sponsor,
        address account,
        uint256 maxGasCost,
        uint256 nonce,
        uint64 deadline
    ) external view returns (bytes32);
    function reservationOf(bytes32 operationId) external view returns (
        address sponsor,
        address account,
        uint256 reservedAmount,
        uint256 maxGasCost,
        uint64 feeBps,
        bool active
    );
    function deposit(uint256 amount) external;
    function withdraw(uint256 amount) external;
    function validateSponsorship(
        address sponsor,
        address account,
        uint256 maxGasCost,
        uint256 nonce,
        uint64 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external returns (bytes32 operationId);
    function cancelSponsorship(bytes32 operationId) external;
    function postOp(bytes32 operationId, uint256 actualGasCost) external;
    function setPaused(bool paused) external;
}
