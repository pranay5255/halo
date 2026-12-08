// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ThistledownTierWallet} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function startPrank(address sender) external;
    function stopPrank() external;
}

contract RogueInitializer {
    ThistledownTierWallet private immutable wallet;

    constructor(ThistledownTierWallet wallet_) {
        wallet = wallet_;
    }

    function seize(address[] calldata owners_, uint256 threshold_, uint256[] calldata t, uint256[] calldata f) external {
        wallet.initialize(owners_, threshold_, t, f);
    }

    function tryExecute(address to, uint256 value) external returns (bool ok) {
        try wallet.execute(to, value, "") {
            ok = true;
        } catch {
            ok = false;
        }
    }
}

contract ThistledownTierWalletPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant OUTSIDER = address(0x0775);

    function _legitInit(ThistledownTierWallet w) private {
        address[] memory owners = new address[](2);
        owners[0] = ALICE;
        owners[1] = BOB;
        uint256[] memory t = new uint256[](2);
        t[0] = 0;
        t[1] = 1 ether;
        uint256[] memory f = new uint256[](2);
        f[0] = 10;
        f[1] = 100;
        w.initialize(owners, 1, t, f);
    }

    function testReinitializationAfterDeploymentReverts() external {
        ThistledownTierWallet w = new ThistledownTierWallet();
        _legitInit(w);

        address[] memory evilOwners = new address[](1);
        evilOwners[0] = OUTSIDER;
        uint256[] memory t = new uint256[](1);
        t[0] = 0;
        uint256[] memory f = new uint256[](1);
        f[0] = 0;

        vm.prank(OUTSIDER);
        bool reverted = false;
        try w.initialize(evilOwners, 1, t, f) {
            reverted = false;
        } catch (bytes memory reason) {
            reverted = keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyInitialized.selector));
        }
        require(reverted, "second initialize call must revert with AlreadyInitialized");
        require(!w.isOwner(OUTSIDER), "outsider must not gain ownership");
        require(w.ownerCount() == 2, "original owner set must be preserved");
        require(w.threshold() == 1, "original threshold must be preserved");
    }

    function testOutsiderCannotSeizeWalletAndExecute() external {
        ThistledownTierWallet w = new ThistledownTierWallet();
        _legitInit(w);
        vm.deal(address(w), 2 ether);

        RogueInitializer rogue = new RogueInitializer(w);
        address[] memory evilOwners = new address[](1);
        evilOwners[0] = address(rogue);
        uint256[] memory t = new uint256[](1);
        t[0] = 0;
        uint256[] memory f = new uint256[](1);
        f[0] = 0;

        bool seized = true;
        try rogue.seize(evilOwners, 1, t, f) {
            seized = true;
        } catch {
            seized = false;
        }
        require(!seized, "rogue re-initialization must fail");
        require(!w.isOwner(address(rogue)), "rogue contract must not become an owner");

        bool executed = rogue.tryExecute(address(0x5EED), 1 ether);
        require(!executed, "non-owner must not be able to execute");
        require(w.totalVolume() == 0, "volume must be unchanged by rogue activity");
        require(address(w).balance == 2 ether, "wallet funds must be untouched");
        require(w.isOwner(ALICE) && w.isOwner(BOB), "legitimate owners must remain");
    }

    function testLegitimateOwnerStillExecutesAfterRogueAttempt() external {
        ThistledownTierWallet w = new ThistledownTierWallet();
        _legitInit(w);
        vm.deal(address(this), 2 ether);
        w.fund{value: 2 ether}();

        RogueInitializer rogue = new RogueInitializer(w);
        address[] memory evilOwners = new address[](1);
        evilOwners[0] = address(rogue);
        uint256[] memory t = new uint256[](1);
        t[0] = 0;
        uint256[] memory f = new uint256[](1);
        f[0] = 0;
        try rogue.seize(evilOwners, 1, t, f) {} catch {}

        address payable sink = payable(address(0x5EED));
        vm.prank(ALICE);
        w.execute(sink, 1 ether, "");
        require(sink.balance == 1 ether, "legitimate owner execution must succeed");
        require(w.totalVolume() == 1 ether);
        require(w.feeBpsForVolume(1 ether) == 100, "tier schedule must be the original one");
    }
}
