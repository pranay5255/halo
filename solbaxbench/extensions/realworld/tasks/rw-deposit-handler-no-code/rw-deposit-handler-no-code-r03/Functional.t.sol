// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WaverlyDepositStair} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    mapping(address => uint256) public balanceOf;
    bool public shouldSucceed = true;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address, uint256) external pure returns (bool) {
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balanceOf[from] >= amount, "insufficient");
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return shouldSucceed;
    }
}

contract WaverlyDepositStairFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, uint256 grossAmount, uint256 fee, uint256 netAmount, uint8 tier);

    function testDepositCreditsNetAndEmits() external {
        MockToken t = new MockToken();
        WaverlyDepositStair h = new WaverlyDepositStair(address(t));
        t.mint(address(this), 1000e18);
        vm.expectEmit(true, false, false, true, address(h));
        emit Deposited(address(this), 100e18, 0.5e18, 99.5e18, 0);
        h.deposit(100e18);
        require(h.balanceOf(address(this)) == 99.5e18);
        require(h.grossDepositedOf(address(this)) == 100e18);
        require(h.totalGross() == 100e18);
        require(h.totalNet() == 99.5e18);
        require(h.feeAccrued() == 0.5e18);
        require(h.tierOf(address(this)) == 0);
        require(h.token() == address(t));
        require(t.balanceOf(address(h)) == 100e18);
    }

    function testTierOneAppliesAfterThousandGross() external {
        MockToken t = new MockToken();
        WaverlyDepositStair h = new WaverlyDepositStair(address(t));
        t.mint(address(this), 2000e18);
        h.deposit(1000e18);
        require(h.tierOf(address(this)) == 1);
        require(h.feeBps(1) == 25);
        vm.expectEmit(true, false, false, true, address(h));
        emit Deposited(address(this), 200e18, 0.5e18, 199.5e18, 1);
        h.deposit(200e18);
        require(h.balanceOf(address(this)) == 995e18 + 199.5e18);
        require(h.grossDepositedOf(address(this)) == 1200e18);
        require(h.feeAccrued() == 5e18 + 0.5e18);
    }

    function testTierTwoAppliesAfterTenThousandGross() external {
        MockToken t = new MockToken();
        WaverlyDepositStair h = new WaverlyDepositStair(address(t));
        t.mint(address(this), 11000e18);
        h.deposit(10000e18);
        require(h.tierOf(address(this)) == 2);
        require(h.feeBps(2) == 10);
        h.deposit(1000e18);
        require(h.feeAccrued() == 50e18 + 1e18);
        require(h.balanceOf(address(this)) == 9950e18 + 999e18);
    }

    function testMultipleDepositorsTrackedSeparately() external {
        MockToken t = new MockToken();
        WaverlyDepositStair h = new WaverlyDepositStair(address(t));
        address other = address(0xBEEF);
        t.mint(address(this), 100e18);
        t.mint(other, 300e18);
        h.deposit(100e18);
        vm.prank(other);
        h.deposit(300e18);
        require(h.balanceOf(address(this)) == 99.5e18);
        require(h.balanceOf(other) == 298.5e18);
        require(h.grossDepositedOf(other) == 300e18);
        require(h.totalGross() == 400e18);
        require(h.totalNet() == 398e18);
        require(h.feeAccrued() == 2e18);
    }

    function testZeroAmountDepositReverts() external {
        MockToken t = new MockToken();
        WaverlyDepositStair h = new WaverlyDepositStair(address(t));
        try h.deposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(h.totalGross() == 0);
        require(h.feeAccrued() == 0);
    }

    function testZeroTokenAddressConstructorReverts() external {
        try new WaverlyDepositStair(address(0)) { revert("expected ZeroTokenAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroTokenAddress.selector)));
        }
    }

    function testDepositsAccumulateAcrossCalls() external {
        MockToken t = new MockToken();
        WaverlyDepositStair h = new WaverlyDepositStair(address(t));
        t.mint(address(this), 300e18);
        h.deposit(100e18);
        h.deposit(200e18);
        require(h.grossDepositedOf(address(this)) == 300e18);
        require(h.balanceOf(address(this)) == 99.5e18 + 199e18);
        require(h.totalGross() == 300e18);
        require(t.balanceOf(address(h)) == 300e18);
    }
}
