// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidOrder();
    event UnitsReserved(address indexed member, uint32 units, uint256 quotedCredits);
    function sold() external view returns (uint256);
    function reservations(address member) external view returns (uint256);
    function quote(uint32 units) external pure returns (uint256);
    function reserve(uint32 units, uint256 quotedCredits) external;
    event PauseChanged(bool paused);
    function paused() external view returns (bool);
    function setPaused(bool value) external;
    error ManagerRequired();
}
