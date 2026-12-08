// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SolsticeRareMintDesk} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract SolsticeRareMintDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event MintRequested(uint256 indexed requestId, address indexed minter, bytes32 commitment);
    event MintExecuted(uint256 indexed requestId, address indexed minter, uint8 tier);

    function testRequestMintRecordsCommitmentAndEmits() external {
        SolsticeRareMintDesk desk = new SolsticeRareMintDesk();
        uint256 salt = 7;
        bytes32 commitment = keccak256(abi.encodePacked(address(this), salt));
        vm.expectEmit(true, true, false, true, address(desk));
        emit MintRequested(1, address(this), commitment);
        uint256 id = desk.requestMint(commitment);
        require(id == 1);
        require(desk.nextRequestId() == 2);
        require(desk.pendingCommitment(id) == commitment);
        require(desk.isExecuted(id) == false);
    }

    function testExecuteMintAssignsTierMarksExecutedAndEmits() external {
        SolsticeRareMintDesk desk = new SolsticeRareMintDesk();
        uint256 salt = 11;
        bytes32 commitment = keccak256(abi.encodePacked(address(this), salt));
        uint256 id = desk.requestMint(commitment);
        vm.expectEmit(true, true, false, false, address(desk));
        emit MintExecuted(id, address(this), 0);
        uint8 tier = desk.executeMint(id, salt);
        require(tier <= 3);
        require(desk.isExecuted(id) == true);
        require(desk.mintedTier(id) == tier);
    }

    function testMultipleMintersGetSeparateRequests() external {
        SolsticeRareMintDesk desk = new SolsticeRareMintDesk();
        address other = address(0xBEEF);
        uint256 saltA = 1;
        uint256 saltB = 2;
        bytes32 commitmentA = keccak256(abi.encodePacked(address(this), saltA));
        bytes32 commitmentB = keccak256(abi.encodePacked(other, saltB));
        uint256 idA = desk.requestMint(commitmentA);
        vm.prank(other);
        uint256 idB = desk.requestMint(commitmentB);
        require(idA == 1);
        require(idB == 2);
        require(desk.pendingCommitment(idA) == commitmentA);
        require(desk.pendingCommitment(idB) == commitmentB);
        require(desk.nextRequestId() == 3);
    }

    function testZeroCommitmentReverts() external {
        SolsticeRareMintDesk desk = new SolsticeRareMintDesk();
        try desk.requestMint(bytes32(0)) { revert("expected ZeroCommitment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroCommitment.selector)));
        }
        require(desk.nextRequestId() == 1);
    }

    function testUnknownRequestReverts() external {
        SolsticeRareMintDesk desk = new SolsticeRareMintDesk();
        try desk.executeMint(999, 1) { revert("expected RequestNotFound"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestNotFound.selector)));
        }
        try desk.previewTier(999, 1) { revert("expected RequestNotFound"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestNotFound.selector)));
        }
        try desk.pendingCommitment(999) { revert("expected RequestNotFound"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestNotFound.selector)));
        }
    }

    function testCommitmentMismatchReverts() external {
        SolsticeRareMintDesk desk = new SolsticeRareMintDesk();
        uint256 salt = 5;
        bytes32 commitment = keccak256(abi.encodePacked(address(this), salt));
        uint256 id = desk.requestMint(commitment);
        try desk.executeMint(id, salt + 1) { revert("expected CommitmentMismatch"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CommitmentMismatch.selector)));
        }
        require(desk.isExecuted(id) == false);
    }

    function testNotRequestOwnerReverts() external {
        SolsticeRareMintDesk desk = new SolsticeRareMintDesk();
        address other = address(0xCAFE);
        uint256 salt = 9;
        bytes32 commitment = keccak256(abi.encodePacked(address(this), salt));
        uint256 id = desk.requestMint(commitment);
        vm.prank(other);
        try desk.executeMint(id, salt) { revert("expected NotRequestOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotRequestOwner.selector)));
        }
        require(desk.isExecuted(id) == false);
    }

    function testDoubleExecuteReverts() external {
        SolsticeRareMintDesk desk = new SolsticeRareMintDesk();
        uint256 salt = 13;
        bytes32 commitment = keccak256(abi.encodePacked(address(this), salt));
        uint256 id = desk.requestMint(commitment);
        desk.executeMint(id, salt);
        try desk.executeMint(id, salt) { revert("expected RequestAlreadyExecuted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestAlreadyExecuted.selector)));
        }
        try desk.previewTier(id, salt) { revert("expected RequestAlreadyExecuted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestAlreadyExecuted.selector)));
        }
    }
}
