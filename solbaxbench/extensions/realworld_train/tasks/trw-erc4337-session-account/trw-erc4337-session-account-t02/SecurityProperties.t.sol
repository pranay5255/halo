// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FernSessionAccount} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function addr(uint256 privateKey) external returns (address);
}

contract FernSessionAccountPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant EP = address(0x0E0);
    address private constant TARGET = address(0x9A1);

    uint8 private sigV;
    bytes32 private sigR;
    bytes32 private sigS;

    function _sign(FernSessionAccount acct, address key, uint256 value) private {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(1, acct.scheduleDigest(key, TARGET, value));
        sigV = v;
        sigR = r;
        sigS = s;
    }

    function testExecutorCallRestrictedToEntryPoint() external {
        FernSessionAccount acct = new FernSessionAccount(address(this), EP);
        address key = vm.addr(1);
        acct.registerSessionKey(key, 2 ether, uint64(block.timestamp + 3600));
        vm.deal(address(this), 5 ether);
        acct.fund{value: 3 ether}();
        _sign(acct, key, 1 ether);
        acct.scheduleCall(key, TARGET, 1 ether, sigV, sigR, sigS);

        address rogue = address(0x06E6);
        vm.prank(rogue);
        try acct.executeCall(1) { revert("expected NotEntryPoint"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotEntryPoint.selector)));
        }
        require(address(acct).balance == 3 ether, "eth left account through a direct call");
        require(TARGET.balance == 0, "target paid through a direct call");
    }

    function testApprovalBoundToDeployedAccountAddress() external {
        address key = vm.addr(1);
        FernSessionAccount acctA = new FernSessionAccount(address(this), EP);
        FernSessionAccount acctB = new FernSessionAccount(address(this), EP);
        acctA.registerSessionKey(key, 2 ether, uint64(block.timestamp + 3600));
        acctB.registerSessionKey(key, 2 ether, uint64(block.timestamp + 3600));

        _sign(acctA, key, 1 ether);
        acctA.scheduleCall(key, TARGET, 1 ether, sigV, sigR, sigS);

        try acctB.scheduleCall(key, TARGET, 1 ether, sigV, sigR, sigS) { revert("expected InvalidSignature"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
        require(acctB.requestCount() == 0, "authorisation accepted on a different deployment");
    }
}
