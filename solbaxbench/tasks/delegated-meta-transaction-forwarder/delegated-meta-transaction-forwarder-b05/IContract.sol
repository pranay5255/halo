// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotAdmin();
    error NotOperator();
    error ZeroAddress();
    error ZeroTarget();
    error Expired();
    error NonceMismatch();
    error InvalidSignature();

    event OperatorUpdated(address indexed account);
    event Forwarded(address indexed signer, address indexed target, uint256 nonce, bool success);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function domainSeparator() external view returns (bytes32);
    function nonces(address signer) external view returns (uint256);
    function setOperator(address account) external;
    function execute(
        address signer,
        address target,
        bytes calldata data,
        uint256 nonce,
        uint256 deadline,
        bytes calldata signature
    ) external returns (bool success, bytes memory returndata);
}
