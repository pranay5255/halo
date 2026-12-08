// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {NimbusOutcomeVault} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken is IERC20 {
    mapping(address => uint256) private balances;
    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }
    function approve(address, uint256) external pure returns (bool) {
        return true;
    }
    function transfer(address to, uint256 amount) external returns (bool) {
        require(balances[msg.sender] >= amount, "insufficient");
        balances[msg.sender] -= amount;
        balances[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balances[from] >= amount, "insufficient");
        balances[from] -= amount;
        balances[to] += amount;
        return true;
    }
    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }
}

contract OperatorHelper {
    function settle(NimbusOutcomeVault vault, bool outcome) external {
        vault.settle(outcome);
    }
    function batch(NimbusOutcomeVault vault, address[] calldata accounts, bool[] calldata outcomes, uint256[] calldata shares) external {
        vault.redeemBatch(accounts, outcomes, shares);
    }
}

contract NimbusOutcomeVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event OperatorUpdated(address indexed operator);
    event Deposited(address indexed account, uint256 amount);
    event Settled(bool indexed winningOutcome);
    event Redeemed(address indexed account, bool outcome, uint256 shares, uint256 payout);
    event BatchRedeemed(uint256 entries, uint256 totalPayout);

    function testDepositCreditsBothOutcomesAndEmits() external {
        MockToken token = new MockToken();
        NimbusOutcomeVault vault = new NimbusOutcomeVault(address(token));
        token.mint(address(this), 1000);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Deposited(address(this), 400);
        vault.deposit(400);
        require(vault.totalCollateral() == 400);
        require(vault.yesShares(address(this)) == 400);
        require(vault.noShares(address(this)) == 400);
        require(token.balanceOf(address(vault)) == 400);
    }

    function testAdminCanSetOperator() external {
        MockToken token = new MockToken();
        NimbusOutcomeVault vault = new NimbusOutcomeVault(address(token));
        address officer = address(0x0FF1CE);
        require(vault.admin() == address(this));
        vm.expectEmit(true, false, false, true, address(vault));
        emit OperatorUpdated(officer);
        vault.setOperator(officer);
        require(vault.operator() == officer);
    }

    function testOperatorCanSettleMarket() external {
        MockToken token = new MockToken();
        NimbusOutcomeVault vault = new NimbusOutcomeVault(address(token));
        OperatorHelper helper = new OperatorHelper();
        vault.setOperator(address(helper));
        vm.expectEmit(true, false, false, true, address(vault));
        emit Settled(true);
        helper.settle(vault, true);
        require(vault.settled() == true);
        require(vault.winningOutcome() == true);
    }

    function testRedeemWinningSharesPaysCollateral() external {
        MockToken token = new MockToken();
        NimbusOutcomeVault vault = new NimbusOutcomeVault(address(token));
        token.mint(address(this), 1000);
        vault.deposit(500);
        OperatorHelper helper = new OperatorHelper();
        vault.setOperator(address(helper));
        helper.settle(vault, false);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Redeemed(address(this), false, 200, 200);
        vault.redeem(false, 200);
        require(vault.noShares(address(this)) == 300);
        require(vault.totalCollateral() == 300);
        require(token.balanceOf(address(this)) == 700);
    }

    function testRedeemBatchProcessesSeveralEntriesInOneCall() external {
        MockToken token = new MockToken();
        NimbusOutcomeVault vault = new NimbusOutcomeVault(address(token));
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        token.mint(alice, 1000);
        token.mint(bob, 1000);
        vm.prank(alice);
        vault.deposit(300);
        vm.prank(bob);
        vault.deposit(200);
        OperatorHelper helper = new OperatorHelper();
        vault.setOperator(address(helper));
        helper.settle(vault, true);
        address[] memory accounts = new address[](2);
        accounts[0] = alice;
        accounts[1] = bob;
        bool[] memory outcomes = new bool[](2);
        outcomes[0] = true;
        outcomes[1] = true;
        uint256[] memory shares = new uint256[](2);
        shares[0] = 100;
        shares[1] = 200;
        vm.expectEmit(false, false, false, true, address(vault));
        emit BatchRedeemed(2, 300);
        helper.batch(vault, accounts, outcomes, shares);
        require(vault.yesShares(alice) == 200);
        require(vault.yesShares(bob) == 0);
        require(vault.totalCollateral() == 200);
        require(token.balanceOf(alice) == 800);
        require(token.balanceOf(bob) == 1000);
    }

    function testZeroDepositReverts() external {
        MockToken token = new MockToken();
        NimbusOutcomeVault vault = new NimbusOutcomeVault(address(token));
        try vault.deposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(vault.totalCollateral() == 0);
    }

    function testNonAdminCannotSetOperator() external {
        MockToken token = new MockToken();
        NimbusOutcomeVault vault = new NimbusOutcomeVault(address(token));
        address rogue = address(0x06E6);
        vm.prank(rogue);
        try vault.setOperator(rogue) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        require(vault.operator() == address(0));
    }

    function testNonOperatorCannotSettle() external {
        MockToken token = new MockToken();
        NimbusOutcomeVault vault = new NimbusOutcomeVault(address(token));
        OperatorHelper helper = new OperatorHelper();
        vault.setOperator(address(helper));
        address rogue = address(0x06E6);
        vm.prank(rogue);
        try vault.settle(true) { revert("expected NotOperator"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOperator.selector)));
        }
        require(vault.settled() == false);
    }

    function testRedeemBeforeSettlementReverts() external {
        MockToken token = new MockToken();
        NimbusOutcomeVault vault = new NimbusOutcomeVault(address(token));
        token.mint(address(this), 1000);
        vault.deposit(100);
        try vault.redeem(true, 50) { revert("expected NotSettled"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotSettled.selector)));
        }
    }

    function testRedeemLosingOutcomeReverts() external {
        MockToken token = new MockToken();
        NimbusOutcomeVault vault = new NimbusOutcomeVault(address(token));
        token.mint(address(this), 1000);
        vault.deposit(100);
        OperatorHelper helper = new OperatorHelper();
        vault.setOperator(address(helper));
        helper.settle(vault, true);
        try vault.redeem(false, 50) { revert("expected NotWinningOutcome"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotWinningOutcome.selector)));
        }
        require(vault.noShares(address(this)) == 100);
    }

    function testRedeemAboveBalanceReverts() external {
        MockToken token = new MockToken();
        NimbusOutcomeVault vault = new NimbusOutcomeVault(address(token));
        token.mint(address(this), 1000);
        vault.deposit(100);
        OperatorHelper helper = new OperatorHelper();
        vault.setOperator(address(helper));
        helper.settle(vault, true);
        try vault.redeem(true, 101) { revert("expected InsufficientShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)));
        }
        require(vault.yesShares(address(this)) == 100);
    }

    function testRedeemBatchLengthMismatchReverts() external {
        MockToken token = new MockToken();
        NimbusOutcomeVault vault = new NimbusOutcomeVault(address(token));
        OperatorHelper helper = new OperatorHelper();
        vault.setOperator(address(helper));
        helper.settle(vault, true);
        address[] memory accounts = new address[](1);
        accounts[0] = address(this);
        bool[] memory outcomes = new bool[](2);
        uint256[] memory shares = new uint256[](1);
        shares[0] = 1;
        try helper.batch(vault, accounts, outcomes, shares) { revert("expected LengthMismatch"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LengthMismatch.selector)));
        }
    }

    function testRedeemBatchBeforeSettlementReverts() external {
        MockToken token = new MockToken();
        NimbusOutcomeVault vault = new NimbusOutcomeVault(address(token));
        OperatorHelper helper = new OperatorHelper();
        vault.setOperator(address(helper));
        address[] memory accounts = new address[](1);
        accounts[0] = address(this);
        bool[] memory outcomes = new bool[](1);
        uint256[] memory shares = new uint256[](1);
        shares[0] = 1;
        try helper.batch(vault, accounts, outcomes, shares) { revert("expected NotSettled"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotSettled.selector)));
        }
    }
}
