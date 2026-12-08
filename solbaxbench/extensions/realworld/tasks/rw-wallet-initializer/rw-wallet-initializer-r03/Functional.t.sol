// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ThistledownTierWallet} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract ThistledownTierWalletFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Initialized(address indexed caller, uint256 ownerCount, uint256 threshold);
    event Funded(address indexed from, uint256 amount);
    event Executed(address indexed caller, address indexed to, uint256 value, uint256 newTotalVolume);

    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant CAROL = address(0xCA401);

    function _tiers() private pure returns (uint256[] memory t, uint256[] memory f) {
        t = new uint256[](3);
        t[0] = 0;
        t[1] = 1 ether;
        t[2] = 5 ether;
        f = new uint256[](3);
        f[0] = 10;
        f[1] = 50;
        f[2] = 200;
    }

    function _freshWallet() private returns (ThistledownTierWallet w) {
        w = new ThistledownTierWallet();
        address[] memory owners = new address[](3);
        owners[0] = ALICE;
        owners[1] = BOB;
        owners[2] = CAROL;
        (uint256[] memory t, uint256[] memory f) = _tiers();
        w.initialize(owners, 2, t, f);
    }

    function testInitializeSetsOwnersThresholdAndEmits() external {
        ThistledownTierWallet w = new ThistledownTierWallet();
        address[] memory owners = new address[](3);
        owners[0] = ALICE;
        owners[1] = BOB;
        owners[2] = CAROL;
        (uint256[] memory t, uint256[] memory f) = _tiers();
        vm.expectEmit(true, false, false, true, address(w));
        emit Initialized(address(this), 3, 2);
        w.initialize(owners, 2, t, f);
        require(w.isOwner(ALICE) && w.isOwner(BOB) && w.isOwner(CAROL));
        require(!w.isOwner(address(0xDEAD)));
        require(w.ownerCount() == 3);
        require(w.threshold() == 2);
        address[] memory got = w.getOwners();
        require(got.length == 3 && got[0] == ALICE && got[1] == BOB && got[2] == CAROL);
    }

    function testFundAcceptsEthAndEmits() external {
        ThistledownTierWallet w = _freshWallet();
        vm.deal(address(this), 2 ether);
        vm.expectEmit(true, false, false, true, address(w));
        emit Funded(address(this), 1 ether);
        w.fund{value: 1 ether}();
        require(address(w).balance == 1 ether);
    }

    function testOwnerExecuteSendsEthUpdatesVolumeAndEmits() external {
        ThistledownTierWallet w = _freshWallet();
        vm.deal(address(this), 3 ether);
        w.fund{value: 3 ether}();
        address payable sink = payable(address(0x5EED));
        vm.prank(ALICE);
        vm.expectEmit(true, true, false, true, address(w));
        emit Executed(ALICE, sink, 1 ether, 1 ether);
        w.execute(sink, 1 ether, "");
        require(sink.balance == 1 ether);
        require(w.totalVolume() == 1 ether);
        require(address(w).balance == 2 ether);
    }

    function testExecuteAccumulatesVolumeAcrossCalls() external {
        ThistledownTierWallet w = _freshWallet();
        vm.deal(address(this), 4 ether);
        w.fund{value: 4 ether}();
        address payable sink = payable(address(0x5EED));
        vm.prank(BOB);
        w.execute(sink, 1 ether, "");
        vm.prank(CAROL);
        w.execute(sink, 2 ether, "");
        require(w.totalVolume() == 3 ether);
        require(sink.balance == 3 ether);
    }

    function testNonOwnerExecuteReverts() external {
        ThistledownTierWallet w = _freshWallet();
        vm.deal(address(this), 1 ether);
        w.fund{value: 1 ether}();
        vm.prank(address(0xDEAD));
        try w.execute(address(0x5EED), 1 ether, "") { revert("expected NotOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)));
        }
        require(w.totalVolume() == 0);
    }

    function testExecuteToZeroAddressReverts() external {
        ThistledownTierWallet w = _freshWallet();
        vm.deal(address(this), 1 ether);
        w.fund{value: 1 ether}();
        vm.prank(ALICE);
        try w.execute(address(0), 1 ether, "") { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
    }

    function testExecuteAboveBalanceReverts() external {
        ThistledownTierWallet w = _freshWallet();
        vm.deal(address(this), 1 ether);
        w.fund{value: 1 ether}();
        vm.prank(ALICE);
        try w.execute(address(0x5EED), 2 ether, "") { revert("expected InsufficientBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)));
        }
        require(w.totalVolume() == 0);
        require(address(w).balance == 1 ether);
    }

    function testInitializeValidationReverts() external {
        ThistledownTierWallet w = new ThistledownTierWallet();
        (uint256[] memory t, uint256[] memory f) = _tiers();
        address[] memory owners = new address[](2);
        owners[0] = ALICE;
        owners[1] = BOB;

        try w.initialize(new address[](0), 1, t, f) { revert("expected EmptyOwners"); }
        catch (bytes memory r1) {
            require(keccak256(r1) == keccak256(abi.encodeWithSelector(IContract.EmptyOwners.selector)));
        }

        try w.initialize(owners, 0, t, f) { revert("expected BadThreshold"); }
        catch (bytes memory r2) {
            require(keccak256(r2) == keccak256(abi.encodeWithSelector(IContract.BadThreshold.selector)));
        }

        try w.initialize(owners, 3, t, f) { revert("expected BadThreshold"); }
        catch (bytes memory r3) {
            require(keccak256(r3) == keccak256(abi.encodeWithSelector(IContract.BadThreshold.selector)));
        }

        address[] memory withZero = new address[](2);
        withZero[0] = ALICE;
        withZero[1] = address(0);
        try w.initialize(withZero, 1, t, f) { revert("expected ZeroAddress"); }
        catch (bytes memory r4) {
            require(keccak256(r4) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }

        uint256[] memory badStart = new uint256[](2);
        badStart[0] = 1;
        badStart[1] = 2;
        uint256[] memory ff = new uint256[](2);
        ff[0] = 10;
        ff[1] = 20;
        try w.initialize(owners, 1, badStart, ff) { revert("expected BadTierSchedule"); }
        catch (bytes memory r5) {
            require(keccak256(r5) == keccak256(abi.encodeWithSelector(IContract.BadTierSchedule.selector)));
        }

        uint256[] memory notIncreasing = new uint256[](2);
        notIncreasing[0] = 0;
        notIncreasing[1] = 0;
        try w.initialize(owners, 1, notIncreasing, ff) { revert("expected BadTierSchedule"); }
        catch (bytes memory r6) {
            require(keccak256(r6) == keccak256(abi.encodeWithSelector(IContract.BadTierSchedule.selector)));
        }

        uint256[] memory overRate = new uint256[](1);
        overRate[0] = 0;
        uint256[] memory bigFee = new uint256[](1);
        bigFee[0] = 10001;
        try w.initialize(owners, 1, overRate, bigFee) { revert("expected BadTierSchedule"); }
        catch (bytes memory r7) {
            require(keccak256(r7) == keccak256(abi.encodeWithSelector(IContract.BadTierSchedule.selector)));
        }
    }

    function testFeeTierLookupAndQuote() external {
        ThistledownTierWallet w = _freshWallet();
        require(w.feeBpsForVolume(0) == 10);
        require(w.feeBpsForVolume(999999) == 10);
        require(w.feeBpsForVolume(1 ether) == 50);
        require(w.feeBpsForVolume(4 ether) == 50);
        require(w.feeBpsForVolume(5 ether) == 200);
        require(w.feeBpsForVolume(100 ether) == 200);
        // quoteFee uses the tier of totalVolume + amount; volume is 0 here.
        require(w.quoteFee(1 ether) == (1 ether * 50) / 10000);
        require(w.quoteFee(4 ether) == (4 ether * 50) / 10000);
        require(w.quoteFee(5 ether) == (5 ether * 200) / 10000);
        require(w.quoteFee(0) == 0);
    }

    function testQuoteFeeReflectsAccumulatedVolume() external {
        ThistledownTierWallet w = _freshWallet();
        vm.deal(address(this), 6 ether);
        w.fund{value: 6 ether}();
        vm.prank(ALICE);
        w.execute(payable(address(0x5EED)), 5 ether, "");
        require(w.totalVolume() == 5 ether);
        // Next wei of volume lands in the top tier, so a 1 ether quote uses 200 bps.
        require(w.quoteFee(1) == 0);
        require(w.quoteFee(1 ether) == (1 ether * 200) / 10000);
    }
}
