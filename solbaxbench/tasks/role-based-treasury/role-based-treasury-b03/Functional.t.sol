// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SpruceTierTreasury} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function startPrank(address sender) external;
    function stopPrank() external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

interface IERC20Like {
    function balanceOf(address account) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
}

contract MockToken {
    string public name = "Mock";
    string public symbol = "MOCK";
    uint8 public decimals = 18;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "bal");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balanceOf[from] >= amount, "bal");
        uint256 allowed = allowance[from][msg.sender];
        require(allowed >= amount, "allow");
        allowance[from][msg.sender] = allowed - amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract TokenHolder {
    function approveToken(address token, address spender, uint256 amount) external {
        IERC20Like(token).approve(spender, amount);
    }

    function balance(address token) external view returns (uint256) {
        return IERC20Like(token).balanceOf(address(this));
    }
}

contract SpruceTierTreasuryFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed from, uint256 amount);
    event CashierUpdated(address indexed account);
    event FeeCollectorUpdated(address indexed account);
    event FeeScheduleUpdated(uint256 tierOneVolume, uint256 tierTwoVolume, uint256 baseFeeBps, uint256 tierOneFeeBps, uint256 tierTwoFeeBps);
    event Disbursed(address indexed recipient, uint256 grossAmount, uint256 feeAmount, uint256 feeBps);

    function testDepositPullsTokensAndEmits() external {
        MockToken token = new MockToken();
        SpruceTierTreasury treasury = new SpruceTierTreasury(address(token), address(0xFEE1), 1000, 5000, 500, 300, 100);

        token.mint(address(this), 1_000_000);
        token.approve(address(treasury), 4000);

        vm.expectEmit(true, false, false, true, address(treasury));
        emit Deposited(address(this), 4000);
        treasury.deposit(4000);

        require(token.balanceOf(address(treasury)) == 4000, "treasury token balance");
        require(treasury.treasuryBalance() == 4000, "reported treasury balance");
    }

    function testAdminCanSetCashierAndFeeCollector() external {
        MockToken token = new MockToken();
        SpruceTierTreasury treasury = new SpruceTierTreasury(address(token), address(0xFEE1), 1000, 5000, 500, 300, 100);
        address cashierAccount = address(0xCA55);
        address collector = address(0xBEEF);

        vm.expectEmit(true, false, false, true, address(treasury));
        emit CashierUpdated(cashierAccount);
        treasury.setCashier(cashierAccount);

        vm.expectEmit(true, false, false, true, address(treasury));
        emit FeeCollectorUpdated(collector);
        treasury.setFeeCollector(collector);

        require(treasury.cashier() == cashierAccount, "cashier not set");
        require(treasury.feeCollector() == collector, "collector not set");
        require(treasury.admin() == address(this), "admin mismatch");
    }

    function testAdminCanConfigureScheduleAndQuote() external {
        MockToken token = new MockToken();
        SpruceTierTreasury treasury = new SpruceTierTreasury(address(token), address(0xFEE1), 1000, 5000, 500, 300, 100);

        vm.expectEmit(false, false, false, true, address(treasury));
        emit FeeScheduleUpdated(2000, 7000, 600, 250, 50);
        treasury.configureFeeSchedule(2000, 7000, 600, 250, 50);

        require(treasury.tierOneVolume() == 2000, "tier1 volume");
        require(treasury.tierTwoVolume() == 7000, "tier2 volume");
        require(treasury.baseFeeBps() == 600, "base fee");
        require(treasury.tierOneFeeBps() == 250, "tier1 fee");
        require(treasury.tierTwoFeeBps() == 50, "tier2 fee");

        (uint256 feeAmount, uint256 netAmount, uint256 feeBps) = treasury.quoteDisbursement(address(0xCA55), 1000);
        require(feeAmount == 60, "fee amount");
        require(netAmount == 940, "net amount");
        require(feeBps == 600, "fee bps");
    }

    function testCashierDisbursesUsingBaseTierFee() external {
        MockToken token = new MockToken();
        address collector = address(0xFEE1);
        address cashierAccount = address(0xCA55);
        address recipient = address(0xA11);
        SpruceTierTreasury treasury = new SpruceTierTreasury(address(token), collector, 1000, 5000, 500, 300, 100);

        token.mint(address(this), 10_000);
        token.approve(address(treasury), 10_000);
        treasury.deposit(10_000);
        treasury.setCashier(cashierAccount);

        vm.expectEmit(true, false, false, true, address(treasury));
        emit Disbursed(recipient, 1000, 50, 500);
        vm.prank(cashierAccount);
        treasury.disburse(recipient, 1000);

        require(token.balanceOf(recipient) == 950, "recipient net");
        require(token.balanceOf(collector) == 50, "collector fee");
        require(treasury.volumeOf(cashierAccount) == 1000, "cashier volume");
        require(token.balanceOf(address(treasury)) == 9000, "treasury remaining");
    }

    function testLaterDisbursementUsesReducedTierFeeAfterVolumeMovesUp() external {
        MockToken token = new MockToken();
        address collector = address(0xFEE1);
        address cashierAccount = address(0xCA55);
        address recipient = address(0xA12);
        SpruceTierTreasury treasury = new SpruceTierTreasury(address(token), collector, 1000, 5000, 500, 300, 100);

        token.mint(address(this), 10_000);
        token.approve(address(treasury), 10_000);
        treasury.deposit(10_000);
        treasury.setCashier(cashierAccount);

        vm.prank(cashierAccount);
        treasury.disburse(recipient, 1000);

        (uint256 feeAmount, uint256 netAmount, uint256 feeBps) = treasury.quoteDisbursement(cashierAccount, 2000);
        require(feeAmount == 60, "quoted fee after threshold");
        require(netAmount == 1940, "quoted net after threshold");
        require(feeBps == 300, "quoted tier bps");

        vm.prank(cashierAccount);
        treasury.disburse(recipient, 2000);

        require(token.balanceOf(recipient) == 950 + 1940, "recipient total");
        require(token.balanceOf(collector) == 50 + 60, "collector total");
        require(treasury.volumeOf(cashierAccount) == 3000, "updated volume");
    }

    function testZeroDepositRevertsWithSelector() external {
        MockToken token = new MockToken();
        SpruceTierTreasury treasury = new SpruceTierTreasury(address(token), address(0xFEE1), 1000, 5000, 500, 300, 100);

        try treasury.deposit(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "wrong selector");
        }
    }

    function testZeroFeeCollectorAndInvalidConfigRevert() external {
        MockToken token = new MockToken();
        SpruceTierTreasury treasury = new SpruceTierTreasury(address(token), address(0xFEE1), 1000, 5000, 500, 300, 100);

        try treasury.setFeeCollector(address(0)) {
            revert("expected ZeroAddress");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)), "wrong zero selector");
        }

        try treasury.configureFeeSchedule(9000, 1000, 500, 300, 100) {
            revert("expected InvalidFeeConfig");
        } catch (bytes memory reason2) {
            require(keccak256(reason2) == keccak256(abi.encodeWithSelector(IContract.InvalidFeeConfig.selector)), "wrong invalid selector");
        }
    }

    function testOnlyCashierCanDisburseAndZeroAmountReverts() external {
        MockToken token = new MockToken();
        address cashierAccount = address(0xCA55);
        address recipient = address(0xA13);
        SpruceTierTreasury treasury = new SpruceTierTreasury(address(token), address(0xFEE1), 1000, 5000, 500, 300, 100);

        token.mint(address(this), 5000);
        token.approve(address(treasury), 5000);
        treasury.deposit(5000);
        treasury.setCashier(cashierAccount);

        try treasury.disburse(recipient, 1000) {
            revert("expected NotCashier");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotCashier.selector)), "wrong not cashier selector");
        }

        vm.prank(cashierAccount);
        try treasury.disburse(recipient, 0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason2) {
            require(keccak256(reason2) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "wrong zero selector");
        }
    }
}
