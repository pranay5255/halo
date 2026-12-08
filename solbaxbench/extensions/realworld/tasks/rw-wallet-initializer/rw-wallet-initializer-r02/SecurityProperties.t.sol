// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {AlderQuorumWallet} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract RogueInitializerAttacker {
    AlderQuorumWallet private immutable wallet;

    constructor(AlderQuorumWallet wallet_) {
        wallet = wallet_;
    }

    function seizeOwnership() external returns (bool success) {
        address[] memory owners = new address[](1);
        owners[0] = address(this);
        try wallet.initialize(owners, 1) {
            return true;
        } catch (bytes memory reason) {
            if (keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyInitialized.selector))) {
                return false;
            }
            revert("unexpected revert");
        }
    }
}

contract AlderQuorumWalletPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);

    function testOutsiderCannotReinitializeAndTakeOwnership() external {
        AlderQuorumWallet wallet = new AlderQuorumWallet();
        address[] memory owners = new address[](2);
        owners[0] = ALICE;
        owners[1] = BOB;
        vm.prank(ALICE);
        wallet.initialize(owners, 2);

        RogueInitializerAttacker attacker = new RogueInitializerAttacker(wallet);
        bool seized = attacker.seizeOwnership();

        require(!seized, "initialize must be completable only one time");
        require(!wallet.isOwner(address(attacker)), "outsider must not become an owner");
        require(wallet.isOwner(ALICE), "original owner must remain an owner");
        require(wallet.isOwner(BOB), "original owner must remain an owner");
        require(wallet.threshold() == 2, "threshold must remain the configured value");
        address[] memory stored = wallet.getOwners();
        require(stored.length == 2, "owner set must be unchanged");
        require(stored[0] == ALICE && stored[1] == BOB, "owner set must be unchanged");
    }

    function testAfterReinitializeAttemptOriginalOwnersRetainControl() external {
        AlderQuorumWallet wallet = new AlderQuorumWallet();
        address[] memory owners = new address[](2);
        owners[0] = ALICE;
        owners[1] = BOB;
        vm.prank(ALICE);
        wallet.initialize(owners, 2);

        RogueInitializerAttacker attacker = new RogueInitializerAttacker(wallet);
        attacker.seizeOwnership();

        address stranger = address(0x57A4);
        vm.prank(stranger);
        try wallet.requestExecution(address(0x1), 0, "") { revert("expected NotOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)));
        }
        require(!wallet.isOwner(stranger), "stranger must not gain owner rights");
        require(!wallet.isOwner(address(attacker)), "attacker must not gain owner rights");

        vm.prank(BOB);
        uint256 id = wallet.requestExecution(address(0x2), 0, "");
        require(id == 1, "legitimate owner must still be able to request execution");
        require(wallet.pendingCount() == 1);
    }
}
