// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TieredParcelWrapper} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract TieredVolumeFeeToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => uint256) public sentVolume;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        return _move(msg.sender, to, amount);
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        return _move(from, to, amount);
    }

    function _move(address from, address to, uint256 amount) private returns (bool) {
        uint256 feeBps = _feeBpsFor(from, amount);
        uint256 fee = amount * feeBps / 10000;
        balanceOf[from] -= amount;
        balanceOf[to] += amount - fee;
        sentVolume[from] += amount;
        return true;
    }

    function _feeBpsFor(address from, uint256 amount) private view returns (uint256) {
        if (sentVolume[from] >= 1000) {
            return 1200;
        }
        if (amount >= 500) {
            return 800;
        }
        return 300;
    }
}

contract TieredParcelWrapperPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testTieredDepositAccountingNeverIssuesMoreUnitsThanAssetsHeld() external {
        TieredVolumeFeeToken token = new TieredVolumeFeeToken();
        TieredParcelWrapper wrapper = new TieredParcelWrapper(address(token));
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        token.mint(alice, 2000);
        token.mint(bob, 2000);

        vm.prank(alice);
        wrapper.wrapFor(alice, 200);
        vm.prank(bob);
        wrapper.wrapFor(bob, 700);
        vm.prank(alice);
        wrapper.wrapFor(alice, 900);

        uint256 held = token.balanceOf(address(wrapper));
        uint256 issued = wrapper.totalUnits();
        require(held >= issued, "issued exceeds held assets");
    }

    function testFullRedemptionForRecordedUnitsCompletesAfterTieredDeposits() external {
        TieredVolumeFeeToken token = new TieredVolumeFeeToken();
        TieredParcelWrapper wrapper = new TieredParcelWrapper(address(token));
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        token.mint(alice, 3000);
        token.mint(bob, 3000);

        vm.prank(alice);
        wrapper.wrapFor(alice, 400);
        vm.prank(bob);
        wrapper.wrapFor(bob, 600);
        vm.prank(alice);
        wrapper.wrapFor(alice, 700);

        uint256 aliceUnits = wrapper.unitBalance(alice);
        uint256 bobUnits = wrapper.unitBalance(bob);

        vm.prank(alice);
        wrapper.unwrapTo(alice, aliceUnits);
        vm.prank(bob);
        wrapper.unwrapTo(bob, bobUnits);

        require(wrapper.totalUnits() == 0, "units remain after full redemption");
        require(token.balanceOf(address(wrapper)) >= wrapper.totalUnits(), "negative backing state");
    }

    function testCumulativeVolumeFeeStillKeepsEachDepositBacked() external {
        TieredVolumeFeeToken token = new TieredVolumeFeeToken();
        TieredParcelWrapper wrapper = new TieredParcelWrapper(address(token));
        address alice = address(0xA11CE);

        token.mint(alice, 5000);

        vm.prank(alice);
        wrapper.wrapFor(alice, 300);
        vm.prank(alice);
        wrapper.wrapFor(alice, 400);
        vm.prank(alice);
        wrapper.wrapFor(alice, 500);

        require(
            token.balanceOf(address(wrapper)) >= wrapper.unitBalance(alice),
            "single user units exceed wrapper assets"
        );
    }
}
