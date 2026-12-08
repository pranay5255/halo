// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract CedarIntentForwarder is IContract {
    struct Request { address target; address executor; bytes32 dataHash; }
    mapping(address => uint256) private nextNonce;
    mapping(address => mapping(uint256 => Request)) private requests;
    uint256 private constant HALF_ORDER = 0x7fffffffffffffffffffffffffffffff5d576e7357a4501ddfe92f46681b20a0;

    function nonce(address signer) external view override returns (uint256) { return nextNonce[signer]; }
    function pending(address signer, uint256 id) external view override returns (address target, address executor, bytes32 dataHash) {
        Request storage req = requests[signer][id];
        return (req.target, req.executor, req.dataHash);
    }
    function digest(address signer, address target, address executor, bytes32 dataHash, uint256 id) external view override returns (bytes32) {
        return _digest(signer, target, executor, dataHash, id);
    }
    function _digest(address signer, address target, address executor, bytes32 dataHash, uint256 id) private view returns (bytes32) {
        return keccak256(abi.encode(address(this), block.chainid, signer, target, executor, dataHash, id));
    }
    function submit(address signer, address target, address executor, bytes32 dataHash, uint256 id, uint8 v, bytes32 r, bytes32 s) external override {
        if (signer == address(0) || target == address(0) || executor == address(0)) revert InvalidAddress();
        if (id != nextNonce[signer]) revert InvalidNonce();
        bytes32 message = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", _digest(signer, target, executor, dataHash, id)));
        if ((v != 27 && v != 28) || uint256(s) == 0 || uint256(s) > HALF_ORDER || ecrecover(message, v, r, s) != signer) revert InvalidSignature();
        requests[signer][id] = Request(target, executor, dataHash);
        nextNonce[signer] = id + 1;
        emit Requested(signer, id, executor, target, dataHash);
    }
    function execute(address signer, uint256 id, bytes calldata data) external override returns (bytes memory) {
        Request memory req = requests[signer][id];
        if (req.target == address(0)) revert MissingRequest();
        if (msg.sender != req.executor) revert NotExecutor();
        if (keccak256(data) != req.dataHash) revert DataMismatch();
        delete requests[signer][id];
        (bool ok, bytes memory result) = req.target.call(data);
        if (!ok) revert CallFailed();
        emit Executed(signer, id, req.executor);
        return result;
    }
}
