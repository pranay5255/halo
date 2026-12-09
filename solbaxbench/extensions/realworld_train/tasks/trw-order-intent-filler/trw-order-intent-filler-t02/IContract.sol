// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    struct Order {
        address maker;
        address inputToken;
        address outputToken;
        uint256 amountIn;
        uint256 amountOut;
        uint256 nonce;
        uint64 deadline;
    }

    struct PendingFill {
        address solver;
        address maker;
        address inputToken;
        address outputToken;
        uint256 totalInput;
        uint256 totalOutput;
        uint256 requestedInput;
        uint256 outputEscrow;
        uint256 bond;
        uint64 deadline;
        bool active;
    }

    error ZeroAddress();
    error InvalidOrder();
    error InvalidSignature();
    error Expired();
    error OrderComplete();
    error FillPending();
    error ZeroFill();
    error OverFill();
    error IncorrectBond();
    error EscrowMismatch();
    error NoPendingFill();
    error NotSolver();
    error NoInputReceived();
    error InputAmountExceedsRequest();
    error TokenTransferFailed();
    error BondTransferFailed();
    error NotFeeRecipient();
    error NoFees();

    event FillRequested(
        bytes32 indexed digest,
        address indexed solver,
        uint256 requestedInput,
        uint256 outputEscrow
    );
    event FillExecuted(
        bytes32 indexed digest,
        address indexed solver,
        uint256 receivedInput,
        uint256 makerPaid,
        uint256 feePaid,
        uint256 outputRefunded
    );
    event FillCancelled(
        bytes32 indexed digest,
        address indexed solver,
        uint256 outputReturned,
        uint256 bondReturned
    );
    event FeesWithdrawn(address indexed token, uint256 amount);

    function feeRecipient() external view returns (address);
    function solverBond() external view returns (uint256);
    function feeBps() external view returns (uint256);
    function digestOf(Order calldata order) external view returns (bytes32);
    function filledAmount(bytes32 digest) external view returns (uint256);
    function orderComplete(bytes32 digest) external view returns (bool);
    function accruedFees(address token) external view returns (uint256);
    function pendingOf(bytes32 digest) external view returns (PendingFill memory);

    function requestFill(
        Order calldata order,
        uint256 fillAmount,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external payable returns (bytes32 digest);

    function executeFill(bytes32 digest) external;
    function cancelFill(bytes32 digest) external;
    function withdrawFees(address token) external;
}
