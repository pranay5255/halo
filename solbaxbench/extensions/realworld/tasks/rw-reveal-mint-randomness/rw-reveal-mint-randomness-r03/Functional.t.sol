// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ZephyrCometMint} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract ZephyrCometMintFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Committed(address indexed minter, bytes32 commitment);
    event Minted(address indexed minter, uint256 indexed tokenId, uint8 tier, uint256 feePaid);

    receive() external payable {}

    function testCommitStoresCommitmentAndEmits() external {
        ZephyrCometMint mint = new ZephyrCometMint();
        bytes32 salt = bytes32(uint256(0x1234));
        bytes32 commitment = keccak256(abi.encode(salt, address(this)));
        vm.expectEmit(true, false, false, true, address(mint));
        emit Committed(address(this), commitment);
        mint.commit(commitment);
        require(mint.commitmentOf(address(this)) == commitment);
    }

    function testRevealMintsClearsCommitmentAndEmits() external {
        ZephyrCometMint mint = new ZephyrCometMint();
        bytes32 salt = bytes32(uint256(0xABCD));
        bytes32 commitment = keccak256(abi.encode(salt, address(this)));
        mint.commit(commitment);
        vm.deal(address(this), 1 ether);
        vm.expectEmit(true, true, false, false, address(mint));
        emit Minted(address(this), 1, 0, 0);
        mint.reveal{value: 0.1 ether}(salt);
        require(mint.totalMinted() == 1);
        require(mint.ownerOf(1) == address(this));
        require(mint.commitmentOf(address(this)) == bytes32(0));
        require(mint.tierOf(1) <= 3);
        require(address(mint).balance > 0 && address(mint).balance <= 0.1 ether);
    }

    function testFeeScheduleMatchesTiers() external {
        ZephyrCometMint mint = new ZephyrCometMint();
        require(mint.feeForTier(0) == 0.01 ether);
        require(mint.feeForTier(1) == 0.02 ether);
        require(mint.feeForTier(2) == 0.05 ether);
        require(mint.feeForTier(3) == 0.10 ether);
    }

    function testInvalidTierReverts() external {
        ZephyrCometMint mint = new ZephyrCometMint();
        try mint.feeForTier(4) { revert("expected InvalidTier"); }
        catch (bytes memory reason) {
            require(bytes4(reason) == IContract.InvalidTier.selector);
        }
    }

    function testRevealWithoutCommitmentReverts() external {
        ZephyrCometMint mint = new ZephyrCometMint();
        vm.deal(address(this), 1 ether);
        try mint.reveal{value: 0.1 ether}(bytes32(uint256(1))) { revert("expected NoCommitment"); }
        catch (bytes memory reason) {
            require(bytes4(reason) == IContract.NoCommitment.selector);
        }
        require(mint.totalMinted() == 0);
    }

    function testRevealWithWrongSaltRevertsAndKeepsCommitment() external {
        ZephyrCometMint mint = new ZephyrCometMint();
        bytes32 salt = bytes32(uint256(0x55));
        bytes32 commitment = keccak256(abi.encode(salt, address(this)));
        mint.commit(commitment);
        vm.deal(address(this), 1 ether);
        try mint.reveal{value: 0.1 ether}(bytes32(uint256(0x56))) { revert("expected CommitmentMismatch"); }
        catch (bytes memory reason) {
            require(bytes4(reason) == IContract.CommitmentMismatch.selector);
        }
        require(mint.commitmentOf(address(this)) == commitment);
        require(mint.totalMinted() == 0);
    }

    function testZeroValueRevealRevertsWithInsufficientFee() external {
        ZephyrCometMint mint = new ZephyrCometMint();
        bytes32 salt = bytes32(uint256(0x77));
        mint.commit(keccak256(abi.encode(salt, address(this))));
        try mint.reveal{value: 0}(salt) { revert("expected InsufficientFee"); }
        catch (bytes memory reason) {
            require(bytes4(reason) == IContract.InsufficientFee.selector);
        }
        require(mint.totalMinted() == 0);
    }

    function testMultipleMintersReceiveSequentialIds() external {
        ZephyrCometMint mint = new ZephyrCometMint();
        address other = address(0xBEEF);
        bytes32 saltA = bytes32(uint256(0x01));
        bytes32 saltB = bytes32(uint256(0x02));
        vm.deal(address(this), 1 ether);
        vm.deal(other, 1 ether);
        mint.commit(keccak256(abi.encode(saltA, address(this))));
        vm.prank(other);
        mint.commit(keccak256(abi.encode(saltB, other)));
        mint.reveal{value: 0.1 ether}(saltA);
        vm.prank(other);
        mint.reveal{value: 0.1 ether}(saltB);
        require(mint.totalMinted() == 2);
        require(mint.ownerOf(1) == address(this));
        require(mint.ownerOf(2) == other);
        require(mint.commitmentOf(other) == bytes32(0));
    }
}
