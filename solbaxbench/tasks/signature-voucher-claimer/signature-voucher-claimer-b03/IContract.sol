// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error NotAdmin();
    error ZeroAddress();
    error ZeroAmount();
    error VoucherExpired();
    error AllocationExceeded();
    error InvalidSignature();
    error BadTierConfig();
    error TransferFailed();

    event SignerUpdated(address indexed newSigner);
    event FeeCollectorUpdated(address indexed newCollector);
    event FeeTierUpdated(uint256 tierOneCap, uint256 tierTwoCap, uint16 tierOneBps, uint16 tierTwoBps, uint16 tierThreeBps);
    event VoucherClaimed(address indexed account, uint256 indexed nonce, uint256 grossAmount, uint256 feeAmount, uint256 netAmount, uint256 cumulativeClaimed);

    function admin() external view returns (address);
    function signer() external view returns (address);
    function feeCollector() external view returns (address);
    function token() external view returns (address);
    function tierOneCap() external view returns (uint256);
    function tierTwoCap() external view returns (uint256);
    function tierOneBps() external view returns (uint16);
    function tierTwoBps() external view returns (uint16);
    function tierThreeBps() external view returns (uint16);
    function claimed(address account, uint256 nonce) external view returns (uint256);
    function voucherDigest(address account, uint256 totalAllocation, uint256 nonce, uint256 expiry) external view returns (bytes32);
    function previewClaimFee(address account, uint256 nonce, uint256 amount) external view returns (uint256);
    function setSigner(address newSigner) external;
    function setFeeCollector(address newCollector) external;
    function setFeeTiers(uint256 newTierOneCap, uint256 newTierTwoCap, uint16 newTierOneBps, uint16 newTierTwoBps, uint16 newTierThreeBps) external;
    function claim(uint256 totalAllocation, uint256 nonce, uint256 expiry, uint256 amount, uint8 v, bytes32 r, bytes32 s) external;
}
