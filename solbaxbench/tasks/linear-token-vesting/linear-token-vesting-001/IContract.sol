// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error RegistrarRequired();
    event CreditsReleased(uint256 month, uint256 amount);

    function registrar() external view returns (address);
    function allocation() external view returns (uint256);
    function released() external view returns (uint256);
    function vestedAt(uint256 month) external view returns (uint256);
    function releaseAt(uint256 month) external returns (uint256);
}
