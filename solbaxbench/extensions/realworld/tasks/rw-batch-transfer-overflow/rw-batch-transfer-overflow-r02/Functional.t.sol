// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BorealisBatchToken} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract BorealisBatchTokenFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Transfer(address indexed from, address indexed to, uint256 value);
    event BatchRequested(uint256 indexed requestId, address indexed owner, uint256 total, uint256 count);
    event BatchExecuted(uint256 indexed requestId, address indexed owner, uint256 total);
    event BatchCancelled(uint256 indexed requestId, address indexed owner);

    function testConstructorCreditsDeployer() external {
        BorealisBatchToken token = new BorealisBatchToken(1000);
        require(token.totalSupply() == 1000);
        require(token.balanceOf(address(this)) == 1000);
        require(bytes(token.name()).length > 0);
        require(bytes(token.symbol()).length > 0);
        require(token.decimals() == 18);
    }

    function testTransferMovesTokensAndEmits() external {
        BorealisBatchToken token = new BorealisBatchToken(1000);
        address bob = address(0xB0B);
        vm.expectEmit(true, true, false, true, address(token));
        emit Transfer(address(this), bob, 400);
        bool ok = token.transfer(bob, 400);
        require(ok);
        require(token.balanceOf(address(this)) == 600);
        require(token.balanceOf(bob) == 400);
        require(token.totalSupply() == 1000);
    }

    function testTransferRevertCases() external {
        BorealisBatchToken token = new BorealisBatchToken(100);
        try token.transfer(address(0xB0B), 0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        try token.transfer(address(0), 1) { revert("expected ZeroAddressRecipient"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddressRecipient.selector)));
        }
        try token.transfer(address(0xB0B), 101) { revert("expected InsufficientBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)));
        }
        require(token.balanceOf(address(this)) == 100);
    }

    function testRequestRecordsTotalAndEmits() external {
        BorealisBatchToken token = new BorealisBatchToken(1000);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        address[] memory recipients = new address[](2);
        recipients[0] = alice;
        recipients[1] = bob;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 100;
        amounts[1] = 250;
        vm.expectEmit(true, true, false, true, address(token));
        emit BatchRequested(1, address(this), 350, 2);
        uint256 id = token.requestBatchTransfer(recipients, amounts);
        require(id == 1);
        require(token.batchRequestCount() == 1);
        require(token.batchTotal(1) == 350);
        require(token.balanceOf(address(this)) == 1000);
    }

    function testExecuteAppliesBatchExactlyOnce() external {
        BorealisBatchToken token = new BorealisBatchToken(1000);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        address[] memory recipients = new address[](2);
        recipients[0] = alice;
        recipients[1] = bob;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 100;
        amounts[1] = 250;
        uint256 id = token.requestBatchTransfer(recipients, amounts);
        token.executeBatchTransfer(id);
        require(token.balanceOf(address(this)) == 650);
        require(token.balanceOf(alice) == 100);
        require(token.balanceOf(bob) == 250);
        require(token.totalSupply() == 1000);
        try token.executeBatchTransfer(id) { revert("expected RequestAlreadyExecuted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestAlreadyExecuted.selector)));
        }
    }

    function testCancelFlow() external {
        BorealisBatchToken token = new BorealisBatchToken(1000);
        address alice = address(0xA11CE);
        address[] memory recipients = new address[](1);
        recipients[0] = alice;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 10;
        uint256 id = token.requestBatchTransfer(recipients, amounts);
        vm.expectEmit(true, true, false, false, address(token));
        emit BatchCancelled(id, address(this));
        token.cancelBatchTransfer(id);
        try token.executeBatchTransfer(id) { revert("expected RequestCancelled"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestCancelled.selector)));
        }
        try token.cancelBatchTransfer(id) { revert("expected RequestCancelled"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestCancelled.selector)));
        }
        require(token.balanceOf(address(this)) == 1000);
        require(token.balanceOf(alice) == 0);
    }

    function testMultipleActorsAndOwnership() external {
        BorealisBatchToken token = new BorealisBatchToken(1000);
        address other = address(0x07EA);
        address alice = address(0xA11CE);
        token.transfer(other, 200);
        address[] memory recipients = new address[](1);
        recipients[0] = alice;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 40;
        vm.prank(other);
        uint256 id = token.requestBatchTransfer(recipients, amounts);
        vm.prank(address(this));
        try token.executeBatchTransfer(id) { revert("expected NotRequestOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotRequestOwner.selector)));
        }
        vm.prank(other);
        token.executeBatchTransfer(id);
        require(token.balanceOf(other) == 160);
        require(token.balanceOf(alice) == 40);
    }

    function testRequestValidationAndUnknownRequestReverts() external {
        BorealisBatchToken token = new BorealisBatchToken(100);
        address alice = address(0xA11CE);
        address[] memory recipients = new address[](2);
        recipients[0] = alice;
        recipients[1] = address(0xB0B);
        uint256[] memory one = new uint256[](1);
        one[0] = 1;
        try token.requestBatchTransfer(recipients, one) { revert("expected ArrayLengthMismatch"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ArrayLengthMismatch.selector)));
        }
        address[] memory emptyR = new address[](0);
        uint256[] memory emptyA = new uint256[](0);
        try token.requestBatchTransfer(emptyR, emptyA) { revert("expected EmptyBatch"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.EmptyBatch.selector)));
        }
        address[] memory zeroR = new address[](1);
        zeroR[0] = address(0);
        uint256[] memory small = new uint256[](1);
        small[0] = 1;
        try token.requestBatchTransfer(zeroR, small) { revert("expected ZeroAddressRecipient"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddressRecipient.selector)));
        }
        uint256[] memory tooBig = new uint256[](1);
        tooBig[0] = 101;
        address[] memory okR = new address[](1);
        okR[0] = alice;
        try token.requestBatchTransfer(okR, tooBig) { revert("expected InsufficientBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)));
        }
        try token.executeBatchTransfer(99) { revert("expected RequestNotFound"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestNotFound.selector)));
        }
        try token.batchTotal(99) { revert("expected RequestNotFound"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestNotFound.selector)));
        }
        require(token.batchRequestCount() == 0);
    }
}
