// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotAdmin();
    error NotRelayer();
    error NotGuardian();
    error BridgePaused();
    error AlreadyPaused();
    error NotPaused();
    error ZeroAddress();
    error ZeroAmount();
    error ZeroEpochLength();
    error EpochCapExceeded();
    error RecipientCapExceeded();
    error InsufficientBalance();

    event RelayerUpdated(address indexed relayer);
    event GuardianUpdated(address indexed guardian);
    event EpochCapUpdated(uint256 cap);
    event RecipientCapUpdated(uint256 cap);
    event Paused(address indexed by);
    event Unpaused(address indexed by);
    event Minted(address indexed to, uint256 gross, uint256 fee, uint256 net, uint64 epoch);
    event Burned(address indexed from, uint256 amount);
    event Transfer(address indexed from, address indexed to, uint256 amount);

    function admin() external view returns (address);
    function relayer() external view returns (address);
    function guardian() external view returns (address);
    function paused() external view returns (bool);
    function epochLength() external view returns (uint64);
    function epochCap() external view returns (uint256);
    function recipientCap() external view returns (uint256);
    function currentEpoch() external view returns (uint64);
    function epochUsed() external view returns (uint256);
    function recipientUsed(address account) external view returns (uint256);
    function mintedTotal() external view returns (uint256);
    function burnedTotal() external view returns (uint256);
    function feeAccrued() external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);

    function setRelayer(address account) external;
    function setGuardian(address account) external;
    function setEpochCap(uint256 cap) external;
    function setRecipientCap(uint256 cap) external;
    function pause() external;
    function unpause() external;
    function bridgeMint(address to, uint256 amount) external;
    function bridgeBurn(uint256 amount) external;
    function transfer(address to, uint256 amount) external;
}
