// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotOwner();
    error ZeroAddress();
    error InvalidTierConfig();
    error UnauthorizedTransmitter(uint32 sourceDomain, address caller);
    error AlreadyRelayed(uint32 sourceDomain, bytes32 messageId);
    error InsufficientFee(uint256 required, uint256 provided);
    error TargetCallFailed();
    error NoRefundAvailable();
    error NativeTransferFailed();
    error FeeBalanceTooLow(uint256 requested, uint256 available);

    event DomainConfigured(
        uint32 indexed sourceDomain,
        address indexed transmitter,
        uint64 tier1Limit,
        uint256 tier1Fee,
        uint64 tier2Limit,
        uint256 tier2Fee,
        uint256 tier3Fee
    );
    event MessageRelayed(
        uint32 indexed sourceDomain,
        bytes32 indexed messageId,
        address indexed target,
        address refundTo,
        uint256 feePaid,
        uint256 refundCredited
    );
    event RefundWithdrawn(address indexed account, uint256 amount);
    event FeesCollected(address indexed to, uint256 amount);

    function owner() external view returns (address);
    function setDomainConfig(
        uint32 sourceDomain,
        address transmitter,
        uint64 tier1Limit,
        uint256 tier1Fee,
        uint64 tier2Limit,
        uint256 tier2Fee,
        uint256 tier3Fee
    ) external;
    function relayMessage(
        uint32 sourceDomain,
        bytes32 messageId,
        address target,
        bytes calldata data,
        address refundTo
    ) external payable returns (bytes memory returnData);
    function withdrawRefund() external;
    function collectFees(address payable to, uint256 amount) external;
    function domainTransmitter(uint32 sourceDomain) external view returns (address);
    function relayCount(uint32 sourceDomain) external view returns (uint64);
    function quoteRelayFee(uint32 sourceDomain) external view returns (uint256);
    function refundBalance(address account) external view returns (uint256);
    function collectedFees() external view returns (uint256);
}
