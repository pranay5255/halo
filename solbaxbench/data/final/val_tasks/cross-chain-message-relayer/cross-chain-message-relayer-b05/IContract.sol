// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotAdmin();
    error NotOperator();
    error DomainNotConfigured(uint256 domain);
    error DestinationMismatch();
    error NonceMismatch();
    error InvalidSignature();

    event SourceDomainUpdated(uint256 indexed domain, bool allowed);
    event OperatorUpdated(address indexed operator, bool active);
    event SignerUpdated(address indexed newSigner);
    event MessageRelayed(uint256 indexed sourceDomain, uint256 indexed nonce, bytes payload);

    function admin() external view returns (address);
    function signer() external view returns (address);
    function isSourceDomain(uint256 domain) external view returns (bool);
    function isOperator(address account) external view returns (bool);
    function nextNonce(uint256 sourceDomain) external view returns (uint256);
    function setSourceDomain(uint256 domain, bool allowed) external;
    function setSigner(address newSigner) external;
    function setOperator(address operator, bool active) external;
    function relayMessage(
        uint256 sourceDomain,
        uint256 destinationDomain,
        uint256 nonce,
        bytes calldata payload,
        bytes calldata signature
    ) external;
}
