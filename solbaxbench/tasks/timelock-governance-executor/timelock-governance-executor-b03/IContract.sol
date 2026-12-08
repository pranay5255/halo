// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotAdmin();
    error InvalidTier();
    error FeeTooHigh();
    error UnknownOperation();
    error TooEarly();

    event TierChangeScheduled(
        uint256 indexed operationId,
        uint256 indexed tierId,
        uint256 minVolume,
        uint256 feeBps,
        uint256 executeAfter
    );
    event TierChangeCanceled(uint256 indexed operationId);
    event TierChangeExecuted(uint256 indexed operationId, uint256 indexed tierId);
    event TierConfigured(uint256 indexed tierId, uint256 minVolume, uint256 feeBps);

    function admin() external view returns (address);
    function delaySeconds() external view returns (uint256);
    function nextOperationId() external view returns (uint256);
    function getTier(uint256 tierId) external view returns (bool configured, uint256 minVolume, uint256 feeBps);
    function getScheduledChange(uint256 operationId)
        external
        view
        returns (
            bool exists,
            bool executed,
            uint256 tierId,
            uint256 minVolume,
            uint256 feeBps,
            uint256 executeAfter
        );
    function quoteFee(uint256 volume) external view returns (uint256);
    function scheduleTierChange(uint256 tierId, uint256 minVolume, uint256 feeBps) external returns (uint256 operationId);
    function cancelTierChange(uint256 operationId) external;
    function executeTierChange(uint256 operationId) external;
}
