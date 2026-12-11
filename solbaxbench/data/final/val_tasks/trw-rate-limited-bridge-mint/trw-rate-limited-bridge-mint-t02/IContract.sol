// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error InvalidConfiguration();
    error RoleOverlap();
    error NotRelayer();
    error NotGuardian();
    error NotRequester();
    error ZeroAddress();
    error ZeroAmount();
    error ZeroReceived();
    error TransferFailed();
    error BalanceDecreased();
    error Paused();
    error AlreadyPaused();
    error NotPaused();
    error UnknownRequest();
    error RequestAlreadyExecuted();
    error EpochLimitExceeded();
    error InsufficientBridgeBalance();

    event MintRequested(
        uint256 indexed requestId,
        address indexed depositor,
        address indexed recipient,
        uint256 requestedAmount,
        uint256 fundedAmount
    );
    event RequestRedirected(uint256 indexed requestId, address oldRecipient, address newRecipient);
    event MintExecuted(uint256 indexed requestId, address indexed recipient, uint256 amount, uint256 epochTotal);
    event ReturnRegistered(
        address indexed account,
        bytes32 indexed sourceReceiver,
        uint256 amount,
        uint256 totalBurned
    );
    event RelayerUpdated(address indexed previousRelayer, address indexed newRelayer);
    event BridgePaused(address indexed account);
    event BridgeUnpaused(address indexed account);
    event EpochRolled(uint256 newEpochStart);

    function depositToken() external view returns (address);
    function relayer() external view returns (address);
    function guardian() external view returns (address);
    function epochLimit() external view returns (uint256);
    function epochLength() external view returns (uint64);
    function epochStart() external view returns (uint256);
    function epochMinted() external view returns (uint256);
    function nextRequestId() external view returns (uint256);
    function isPaused() external view returns (bool);
    function totalSupply() external view returns (uint256);
    function bridgeBalanceOf(address account) external view returns (uint256);
    function recipientMinted(address account) external view returns (uint256);
    function returnBurned(address account) external view returns (uint256);

    function requestDetails(uint256 requestId)
        external
        view
        returns (
            address depositor,
            address recipient,
            uint256 requestedAmount,
            uint256 fundedAmount,
            bool executed
        );

    function requestMint(address recipient, uint256 amount) external returns (uint256 requestId);
    function redirectRequest(uint256 requestId, address newRecipient) external;
    function executeMint(uint256 requestId) external;
    function burnForReturn(uint256 amount, bytes32 sourceReceiver) external;
    function pause() external;
    function unpause() external;
    function rotateRelayer(address nextRelayer) external;
}
