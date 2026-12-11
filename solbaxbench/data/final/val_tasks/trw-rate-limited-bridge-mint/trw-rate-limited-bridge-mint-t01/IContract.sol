// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotRelayer();
    error NotGuardian();
    error ZeroAddress();
    error ZeroAmount();
    error BridgePaused();
    error EpochCapExceeded();
    error AccountCapExceeded();
    error InsufficientBalance();

    event Minted(address indexed to, uint256 amount, uint64 indexed epoch);
    event Burned(address indexed from, uint256 amount);
    event Paused(address indexed caller);
    event Unpaused(address indexed caller);
    event RelayerUpdated(address indexed relayer);

    function relayer() external view returns (address);
    function guardian() external view returns (address);
    function epochLength() external view returns (uint64);
    function epochCap() external view returns (uint256);
    function accountCap() external view returns (uint256);
    function epochTotal() external view returns (uint256);
    function currentEpoch() external view returns (uint64);
    function paused() external view returns (bool);
    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function mint(address to, uint256 amount) external;
    function burn(address from, uint256 amount) external;
    function pause() external;
    function unpause() external;
    function setRelayer(address newRelayer) external;
}
