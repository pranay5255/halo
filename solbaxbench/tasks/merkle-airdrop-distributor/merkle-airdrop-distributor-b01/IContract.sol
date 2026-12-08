// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function approve(address spender, uint256 amount) external returns (bool);
}

interface IContract {
    error NotAdmin();
    error ZeroAddress();
    error ZeroAmount();
    error ZeroRoot();
    error InvalidMerkleProof();
    error AllocationExceeded();
    error CapExceeded();
    error TransferFailed();

    event MerkleRootUpdated(bytes32 root);
    event PerAccountCapUpdated(uint256 cap);
    event Funded(address indexed from, uint256 amount);
    event Claimed(address indexed account, uint256 amount);

    function admin() external view returns (address);
    function token() external view returns (address);
    function merkleRoot() external view returns (bytes32);
    function perAccountCap() external view returns (uint256);
    function claimed(address account) external view returns (uint256);
    function setMerkleRoot(bytes32 newRoot) external;
    function setPerAccountCap(uint256 newCap) external;
    function fund(uint256 amount) external;
    function claim(uint256 allocation, uint256 amount, bytes32[] calldata proof) external;
}
