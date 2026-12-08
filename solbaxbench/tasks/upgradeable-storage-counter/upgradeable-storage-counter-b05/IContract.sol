// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotAdmin();
    error NotOperator();
    error FinalVersion();
    error ZeroAmount();
    error CalculationFailed();

    event OperatorSet(address indexed account);
    event Upgraded(uint256 version);
    event Advanced(address indexed operator, uint256 amount, uint256 count);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function version() external view returns (uint256);
    function count() external view returns (uint256);
    function setOperator(address account) external;
    function upgrade() external;
    function advance(uint256 amount) external;
}
