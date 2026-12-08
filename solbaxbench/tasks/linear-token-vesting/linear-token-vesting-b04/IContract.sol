// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IContract {
    error InvalidConfig();
    error Unauthorized();
    error AlreadyFunded();
    error NotFunded();
    error NothingToRelease();
    error TokenTransferFailed();

    event Funded(address indexed admin, uint256 amount);
    event Released(address indexed beneficiary, uint256 amount, uint256 cumulative);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function token() external view returns (address);
    function beneficiary() external view returns (address);
    function start() external view returns (uint64);
    function duration() external view returns (uint64);
    function allocation() external view returns (uint128);
    function funded() external view returns (bool);
    function released() external view returns (uint256);
    function vested() external view returns (uint256);
    function fund() external;
    function release() external;
}
