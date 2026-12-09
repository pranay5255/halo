// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HollowbrookStreamVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract HollowbrookStreamVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant EMPLOYER = address(0xE1);
    address private constant EMPLOYEE = address(0xE2);

    MockToken private token;
    HollowbrookStreamVault private vault;

    event Funded(address indexed employer, uint256 amount);
    event EmployeePaid(address indexed employee, uint256 amount);
    event CancelRequested(address indexed employer, uint64 executeAfter);
    event Cancelled(uint256 employeeAmount, uint256 employerAmount);

    function setUp() external {
        token = new MockToken();
        vault = new HollowbrookStreamVault(address(token), EMPLOYER, EMPLOYEE, 1000, 100, 50);
        token.mint(EMPLOYER, 1_000_000 ether);
    }

    function _fund(uint256 amount) private {
        vm.prank(EMPLOYER);
        vault.fund(amount);
    }

    function testFundPullsTokensAndEmits() external {
        vm.expectEmit(true, false, false, true, address(vault));
        emit Funded(EMPLOYER, 1000 ether);
        _fund(1000 ether);
        require(vault.depositAmount() == 1000 ether, "deposit recorded");
        require(token.balanceOf(address(vault)) == 1000 ether, "vault holds tokens");
        require(token.balanceOf(EMPLOYER) == 999_000 ether, "employer debited");
    }

    function testWithdrawBeforeCliffReverts() external {
        _fund(1000 ether);
        vm.warp(50);
        require(vault.streamedAmount() == 0, "nothing streamed before cliff");
        vm.prank(EMPLOYEE);
        try vault.withdraw() { revert("expected NothingVested"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NothingVested.selector)));
        }
    }

    function testWithdrawPaysVestedAmount() external {
        _fund(1000 ether);
        vm.warp(501);
        require(vault.streamedAmount() == 500 ether, "half term streamed");
        vm.expectEmit(true, false, false, true, address(vault));
        emit EmployeePaid(EMPLOYEE, 500 ether);
        vm.prank(EMPLOYEE);
        vault.withdraw();
        require(token.balanceOf(EMPLOYEE) == 500 ether, "employee paid");
        require(vault.withdrawnByEmployee() == 500 ether, "withdrawal recorded");
    }

    function testRequestCancelEnforcesDelay() external {
        _fund(1000 ether);
        vm.prank(EMPLOYER);
        vm.expectEmit(true, false, false, true, address(vault));
        emit CancelRequested(EMPLOYER, 51);
        vault.requestCancel();
        require(vault.cancelExecuteAt() == 51, "execute-at recorded");
        vm.prank(EMPLOYER);
        try vault.executeCancel() { revert("expected DelayNotPassed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.DelayNotPassed.selector)));
        }
    }

    function testExecuteCancelSplitsDeposit() external {
        _fund(1000 ether);
        vm.warp(401);
        vm.prank(EMPLOYER);
        vault.requestCancel();
        vm.warp(451);
        vm.expectEmit(false, false, false, true, address(vault));
        emit Cancelled(400 ether, 600 ether);
        vm.prank(EMPLOYER);
        vault.executeCancel();
        require(vault.isCancelled(), "cancelled");
        require(token.balanceOf(EMPLOYEE) == 400 ether, "employee share");
        require(token.balanceOf(EMPLOYER) == 999_600 ether, "employer share");
        require(token.balanceOf(address(vault)) == 0, "vault empty");
    }

    function testRoleChecksRevert() external {
        _fund(1000 ether);
        vm.prank(EMPLOYEE);
        try vault.fund(1 ether) { revert("expected NotEmployer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotEmployer.selector)));
        }
        vm.prank(EMPLOYER);
        try vault.withdraw() { revert("expected NotEmployee"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotEmployee.selector)));
        }
        vm.prank(EMPLOYEE);
        try vault.requestCancel() { revert("expected NotEmployer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotEmployer.selector)));
        }
        vm.prank(EMPLOYEE);
        try vault.executeCancel() { revert("expected NotEmployer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotEmployer.selector)));
        }
    }

    function testCancelLifecycleReverts() external {
        _fund(1000 ether);
        vm.prank(EMPLOYER);
        try vault.executeCancel() { revert("expected CancelNotRequested"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CancelNotRequested.selector)));
        }
        vm.prank(EMPLOYER);
        vault.requestCancel();
        vm.prank(EMPLOYER);
        try vault.requestCancel() { revert("expected CancelAlreadyRequested"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CancelAlreadyRequested.selector)));
        }
        vm.warp(52);
        vm.prank(EMPLOYER);
        vault.executeCancel();
        vm.prank(EMPLOYER);
        try vault.executeCancel() { revert("expected AlreadyCancelled"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyCancelled.selector)));
        }
        vm.prank(EMPLOYER);
        try vault.requestCancel() { revert("expected AlreadyCancelled"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyCancelled.selector)));
        }
    }

    function testFundValidationReverts() external {
        vm.prank(EMPLOYER);
        try vault.fund(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        _fund(1000 ether);
        vm.prank(EMPLOYER);
        try vault.fund(1 ether) { revert("expected AlreadyFunded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyFunded.selector)));
        }
    }

    function testConstructorScheduleValidation() external {
        try new HollowbrookStreamVault(address(token), EMPLOYER, EMPLOYEE, 0, 0, 50) {
            revert("expected InvalidSchedule");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSchedule.selector)));
        }
        try new HollowbrookStreamVault(address(token), EMPLOYER, EMPLOYEE, 100, 101, 50) {
            revert("expected InvalidSchedule");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSchedule.selector)));
        }
    }
}
