// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

interface IContract {
    error ValueAboveLimit(uint256 attempted);
    event ValueSet(uint256 value);

    function value() external view returns (uint256);
    function setValue(uint256 next) external;
}
