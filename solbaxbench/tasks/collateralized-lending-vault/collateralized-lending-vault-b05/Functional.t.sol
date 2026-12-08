// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "../src/IContract.sol";
import {CobaltLoanVault} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken is IERC20 {
    string public name;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    constructor(string memory n) { name = n; }
    function totalSupply() external pure returns (uint256) { return 0; }
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function approve(address spender, uint256 amount) external returns (bool) { allowance[msg.sender][spender] = amount; return true; }
    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "insufficient");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balanceOf[from] >= amount, "insufficient");
        require(allowance[from][msg.sender] >= amount, "not allowed");
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract MockFeed is IPriceFeed {
    uint256 public price;
    constructor(uint256 p) { price = p; }
    function setPrice(uint256 p) external { price = p; }
    function latestPrice() external view returns (uint256) { return price; }
}

contract OperatorHelper {
    function setPaused(IContract vault, bool pause) external {
        vault.setPaused(pause);
    }
}

contract CobaltLoanVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event CollateralDeposited(address indexed user, uint256 amount);
    event CollateralWithdrawn(address indexed user, uint256 amount);
    event Borrowed(address indexed user, uint256 amount);
    event Repaid(address indexed user, uint256 amount);
    event OperatorUpdated(address indexed account);
    event PriceFeedUpdated(address indexed feed);
    event CollateralFactorUpdated(uint256 factor);
    event PauseUpdated(bool paused);

    function setUp() private returns (CobaltLoanVault vault, MockToken collateral, MockToken loan, MockFeed feed) {
        collateral = new MockToken("Collateral");
        loan = new MockToken("Loan");
        feed = new MockFeed(2e18);
        vault = new CobaltLoanVault(IERC20(address(collateral)), IERC20(address(loan)), IPriceFeed(address(feed)), 5000);
        collateral.mint(address(this), 1000e18);
        loan.mint(address(vault), 1000000e18);
        collateral.approve(address(vault), type(uint256).max);
        loan.approve(address(vault), type(uint256).max);
    }

    function testDepositCollateralEmitsAndTracks() external {
        (CobaltLoanVault vault, MockToken collateral,,) = setUp();
        vm.expectEmit(true, false, false, true, address(vault));
        emit CollateralDeposited(address(this), 100e18);
        vault.depositCollateral(100e18);
        require(vault.collateralOf(address(this)) == 100e18);
        require(collateral.balanceOf(address(vault)) == 100e18);
    }

    function testBorrowAgainstCollateralEmits() external {
        (CobaltLoanVault vault, MockToken collateral, MockToken loan,) = setUp();
        vault.depositCollateral(100e18);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Borrowed(address(this), 50e18);
        vault.borrow(50e18);
        require(vault.debtOf(address(this)) == 50e18);
        require(loan.balanceOf(address(this)) == 50e18);
    }

    function testRepayReducesDebtAndEmits() external {
        (CobaltLoanVault vault,, MockToken loan,) = setUp();
        vault.depositCollateral(100e18);
        vault.borrow(50e18);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Repaid(address(this), 20e18);
        vault.repay(20e18);
        require(vault.debtOf(address(this)) == 30e18);
        require(loan.balanceOf(address(this)) == 30e18);
        require(loan.balanceOf(address(vault)) == 1000000e18 - 50e18 + 20e18);
    }

    function testWithdrawCollateralWithinLimit() external {
        (CobaltLoanVault vault, MockToken collateral,,) = setUp();
        vault.depositCollateral(100e18);
        vault.borrow(50e18);
        vm.expectEmit(true, false, false, true, address(vault));
        emit CollateralWithdrawn(address(this), 50e18);
        vault.withdrawCollateral(50e18);
        require(vault.collateralOf(address(this)) == 50e18);
        require(collateral.balanceOf(address(this)) == 950e18);
    }

    function testAdminCanSetOperatorAndOperatorCanPause() external {
        (CobaltLoanVault vault,,,) = setUp();
        OperatorHelper officer = new OperatorHelper();
        require(vault.admin() == address(this));
        vm.expectEmit(true, false, false, true, address(vault));
        emit OperatorUpdated(address(officer));
        vault.setOperator(address(officer));
        require(vault.operator() == address(officer));
        vm.expectEmit(false, false, false, true, address(vault));
        emit PauseUpdated(true);
        officer.setPaused(vault, true);
        require(vault.paused() == true);
    }

    function testBorrowWhilePausedReverts() external {
        (CobaltLoanVault vault,,,) = setUp();
        OperatorHelper officer = new OperatorHelper();
        vault.setOperator(address(officer));
        officer.setPaused(vault, true);
        vault.depositCollateral(100e18);
        try vault.borrow(1e18) { revert("expected Paused"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Paused.selector)));
        }
    }

    function testZeroDepositReverts() external {
        (CobaltLoanVault vault,,,) = setUp();
        try vault.depositCollateral(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testOverBorrowRevertsUnderCollateralized() external {
        (CobaltLoanVault vault,,,) = setUp();
        vault.depositCollateral(10e18);
        try vault.borrow(100e18) { revert("expected UnderCollateralized"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnderCollateralized.selector)));
        }
        require(vault.debtOf(address(this)) == 0);
    }

    function testWithdrawAboveBalanceRevertsInsufficientCollateral() external {
        (CobaltLoanVault vault,,,) = setUp();
        vault.depositCollateral(10e18);
        try vault.withdrawCollateral(11e18) { revert("expected InsufficientCollateral"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
    }

    function testNonAdminCannotSetCollateralFactor() external {
        (CobaltLoanVault vault,,,) = setUp();
        address rogue = address(0x06E6);
        vm.prank(rogue);
        try vault.setCollateralFactor(9000) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        require(vault.collateralFactorBps() == 5000);
    }

    function testInvalidFactorReverts() external {
        (CobaltLoanVault vault,,,) = setUp();
        try vault.setCollateralFactor(10001) { revert("expected InvalidFactor"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidFactor.selector)));
        }
    }

    function testZeroPriceFeedRevertsOracleZero() external {
        (CobaltLoanVault vault,,, MockFeed feed) = setUp();
        feed.setPrice(0);
        vault.depositCollateral(10e18);
        try vault.borrow(1e18) { revert("expected OracleZero"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.OracleZero.selector)));
        }
    }
}
