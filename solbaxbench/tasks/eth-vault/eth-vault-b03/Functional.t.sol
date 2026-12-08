// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {VolumeStepVault} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract RejectingWithdrawCaller {
    VolumeStepVault private immutable vault;

    constructor(VolumeStepVault vault_) {
        vault = vault_;
    }

    function depositIntoVault() external payable {
        vault.deposit{value: msg.value}();
    }

    function triggerWithdraw(uint256 grossAmount) external {
        vault.withdraw(grossAmount);
    }

    receive() external payable {
        revert("reject receive");
    }
}

contract VolumeStepVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, uint256 amount, uint256 newLifetimeVolume);
    event Withdrawn(address indexed account, uint256 grossAmount, uint256 feeAmount, uint256 netAmount, address collector);

    receive() external payable {}

    function testDepositCreditsSenderAndEmits() external {
        VolumeStepVault vault = new VolumeStepVault(address(this));
        vm.deal(address(this), 2 ether);

        vm.expectEmit(true, false, false, true, address(vault));
        emit Deposited(address(this), 0.75 ether, 0.75 ether);
        vault.deposit{value: 0.75 ether}();

        require(vault.balanceOf(address(this)) == 0.75 ether, "bad balance");
        require(vault.lifetimeVolumeOf(address(this)) == 0.75 ether, "bad volume");
        require(vault.totalManaged() == 0.75 ether, "bad total");
        require(address(vault).balance == 0.75 ether, "bad eth");
        require(vault.feeCollector() == address(this), "bad collector");
    }

    function testDepositsAccumulateLifetimeVolume() external {
        VolumeStepVault vault = new VolumeStepVault(address(this));
        vm.deal(address(this), 3 ether);

        vault.deposit{value: 0.6 ether}();
        vault.deposit{value: 0.5 ether}();

        require(vault.balanceOf(address(this)) == 1.1 ether, "bad balance");
        require(vault.lifetimeVolumeOf(address(this)) == 1.1 ether, "bad volume");
        require(vault.totalManaged() == 1.1 ether, "bad total");
    }

    function testQuoteUsesTierByLifetimeVolume() external {
        VolumeStepVault vault = new VolumeStepVault(address(this));
        vm.deal(address(this), 6 ether);

        vault.deposit{value: 0.9 ether}();
        (uint256 feeA, uint256 netA) = vault.quoteNetWithdrawal(address(this), 0.4 ether);
        require(feeA == (0.4 ether * 500) / 10_000, "tier1 fee");
        require(netA == 0.4 ether - feeA, "tier1 net");

        vault.deposit{value: 0.2 ether}();
        (uint256 feeB, uint256 netB) = vault.quoteNetWithdrawal(address(this), 0.5 ether);
        require(feeB == (0.5 ether * 200) / 10_000, "tier2 fee");
        require(netB == 0.5 ether - feeB, "tier2 net");

        vault.deposit{value: 4 ether}();
        (uint256 feeC, uint256 netC) = vault.quoteNetWithdrawal(address(this), 1 ether);
        require(feeC == (1 ether * 50) / 10_000, "tier3 fee");
        require(netC == 1 ether - feeC, "tier3 net");
    }

    function testWithdrawPaysNetFeeAndEmits() external {
        VolumeStepVault vault = new VolumeStepVault(address(this));
        vm.deal(address(this), 3 ether);
        vault.deposit{value: 2 ether}();

        uint256 beforeUser = address(this).balance;
        uint256 fee = (1 ether * 200) / 10_000;
        uint256 net = 1 ether - fee;

        vm.expectEmit(true, false, false, true, address(vault));
        emit Withdrawn(address(this), 1 ether, fee, net, address(this));
        vault.withdraw(1 ether);

        require(address(this).balance == beforeUser + 1 ether, "user+collector amount");
        require(vault.balanceOf(address(this)) == 1 ether, "remaining balance");
        require(vault.lifetimeVolumeOf(address(this)) == 2 ether, "volume unchanged");
        require(vault.totalManaged() == 1 ether, "bad total");
        require(address(vault).balance == 1 ether, "bad vault eth");
    }

    function testMultipleActorsTrackedSeparately() external {
        VolumeStepVault vault = new VolumeStepVault(address(this));
        address other = address(0xBEEF);
        vm.deal(address(this), 2 ether);
        vm.deal(other, 6 ether);

        vault.deposit{value: 1 ether}();
        vm.prank(other);
        vault.deposit{value: 5 ether}();

        require(vault.balanceOf(address(this)) == 1 ether, "self balance");
        require(vault.balanceOf(other) == 5 ether, "other balance");
        require(vault.lifetimeVolumeOf(address(this)) == 1 ether, "self volume");
        require(vault.lifetimeVolumeOf(other) == 5 ether, "other volume");
        require(vault.totalManaged() == 6 ether, "total managed");
    }

    function testZeroDepositReverts() external {
        VolumeStepVault vault = new VolumeStepVault(address(this));
        try vault.deposit{value: 0}() {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "wrong error");
        }
    }

    function testZeroWithdrawReverts() external {
        VolumeStepVault vault = new VolumeStepVault(address(this));
        vm.deal(address(this), 1 ether);
        vault.deposit{value: 1 ether}();

        try vault.withdraw(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "wrong error");
        }
    }

    function testWithdrawAboveBalanceReverts() external {
        VolumeStepVault vault = new VolumeStepVault(address(this));
        vm.deal(address(this), 1 ether);
        vault.deposit{value: 1 ether}();

        try vault.withdraw(1 ether + 1) {
            revert("expected InsufficientBalance");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)), "wrong error");
        }
    }

    function testWithdrawRevertsWhenRecipientRejectsNativeValue() external {
        VolumeStepVault vault = new VolumeStepVault(address(this));
        RejectingWithdrawCaller caller = new RejectingWithdrawCaller(vault);
        vm.deal(address(caller), 2 ether);

        caller.depositIntoVault{value: 1 ether}();

        try caller.triggerWithdraw(0.5 ether) {
            revert("expected TransferFailed");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)), "wrong error");
        }

        require(vault.balanceOf(address(caller)) == 1 ether, "balance restored");
        require(vault.totalManaged() == 1 ether, "total restored");
        require(address(vault).balance == 1 ether, "eth restored");
    }
}
