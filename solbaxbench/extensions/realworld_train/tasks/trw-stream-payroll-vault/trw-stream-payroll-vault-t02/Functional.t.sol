// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CinderbrookPayrollVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract CinderbrookFunctionalToken {
    mapping(address => uint256) private balances;
    mapping(address => mapping(address => uint256)) private allowances;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowances[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _move(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowances[from][msg.sender];
        require(allowed >= amount, "allowance");
        allowances[from][msg.sender] = allowed - amount;
        _move(from, to, amount);
        return true;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }

    function _move(address from, address to, uint256 amount) private {
        require(balances[from] >= amount, "balance");
        balances[from] -= amount;
        balances[to] += amount;
    }
}

struct CinderbrookFunctionalFixture {
    CinderbrookPayrollVault vault;
    CinderbrookFunctionalToken token;
}

contract CinderbrookPayrollVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant EMPLOYER = address(0xE100);
    address private constant EMPLOYEE = address(0xE200);
    address private constant OUTSIDER = address(0xE300);
    uint64 private constant START = 1_000_000;
    uint64 private constant CLIFF = 1_000_200;
    uint64 private constant TERM = 1_000;
    uint256 private constant DEPOSIT = 1_000_000;

    event Funded(address indexed employer, uint256 amount);
    event Withdrawn(address indexed employee, uint256 amount, uint256 totalWithdrawn);
    event CancellationRequested(
        address indexed employer,
        uint64 effectiveAt,
        uint64 readyAt,
        uint256 employeeDue,
        uint256 employerDue
    );
    event CancellationExecuted(
        address indexed executor,
        uint256 employeePaid,
        uint256 employerRefunded,
        uint256 totalWithdrawn
    );

    function testFundRecordsScheduleAndEmits() external {
        CinderbrookFunctionalFixture memory f = _empty();
        f.token.mint(EMPLOYER, DEPOSIT);
        vm.prank(EMPLOYER);
        f.token.approve(address(f.vault), DEPOSIT);
        vm.expectEmit(true, false, false, true, address(f.vault));
        emit Funded(EMPLOYER, DEPOSIT);
        vm.prank(EMPLOYER);
        f.vault.fund(DEPOSIT);
        require(_depositOf(f.vault) == DEPOSIT);
        require(_withdrawnOf(f.vault) == 0);
        require(!_isCancelled(f.vault));
        require(f.token.balanceOf(address(f.vault)) == DEPOSIT);
        require(f.token.balanceOf(EMPLOYER) == 0);
        require(f.vault.cancellationDelay() == 86_400);
    }

    function testWithdrawPaysAccruedSalaryAndEmits() external {
        CinderbrookFunctionalFixture memory f = _setup();
        vm.warp(START + 500);
        require(f.vault.vested() == 500_000);
        vm.expectEmit(true, false, false, true, address(f.vault));
        emit Withdrawn(EMPLOYEE, 200_000, 200_000);
        vm.prank(EMPLOYEE);
        f.vault.withdraw(200_000);
        require(f.token.balanceOf(EMPLOYEE) == 200_000);
        require(f.token.balanceOf(address(f.vault)) == 800_000);
        require(_withdrawnOf(f.vault) == 200_000);
        require(f.vault.vested() == 500_000);
    }

    function testRepeatedWithdrawalsStopAtDeposit() external {
        CinderbrookFunctionalFixture memory f = _setup();
        vm.warp(CLIFF);
        vm.prank(EMPLOYEE);
        f.vault.withdraw(50_000);
        vm.warp(START + TERM + 50);
        require(f.vault.vested() == DEPOSIT);
        vm.prank(EMPLOYEE);
        f.vault.withdraw(DEPOSIT - 50_000);
        require(_withdrawnOf(f.vault) == DEPOSIT);
        require(f.token.balanceOf(EMPLOYEE) == DEPOSIT);
        require(f.token.balanceOf(address(f.vault)) == 0);
        require(f.vault.vested() == DEPOSIT);
    }

    function testCancellationRecordsSnapshotAndExecutesSplit() external {
        CinderbrookFunctionalFixture memory f = _setup();
        vm.warp(START + 400);
        vm.prank(EMPLOYEE);
        f.vault.withdraw(100_000);
        vm.warp(START + 500);
        vm.expectEmit(true, false, false, true, address(f.vault));
        emit CancellationRequested(
            EMPLOYER,
            START + 500,
            START + 500 + 86_400,
            400_000,
            500_000
        );
        vm.prank(EMPLOYER);
        f.vault.requestCancellation();
        require(f.vault.vested() == 500_000);
        require(_cancellationMatches(f.vault, START + 500, START + 500 + 86_400, 400_000, 500_000));
        vm.warp(START + 500 + 86_400);
        vm.expectEmit(true, false, false, true, address(f.vault));
        emit CancellationExecuted(OUTSIDER, 400_000, 500_000, 500_000);
        vm.prank(OUTSIDER);
        f.vault.executeCancellation();
        require(f.token.balanceOf(EMPLOYEE) == 500_000);
        require(f.token.balanceOf(EMPLOYER) == 500_000);
        require(f.token.balanceOf(address(f.vault)) == 0);
        require(_withdrawnOf(f.vault) == 500_000);
        require(_isCancelled(f.vault));
        require(f.vault.vested() == 500_000);
        require(_cancellationMatches(f.vault, START + 500, START + 500 + 86_400, 400_000, 500_000));
    }

    function testCancellationBeforeCliffRefundsWholeDeposit() external {
        CinderbrookFunctionalFixture memory f = _setup();
        vm.warp(START + 100);
        vm.prank(EMPLOYER);
        f.vault.requestCancellation();
        require(f.vault.vested() == 0);
        require(_cancellationMatches(f.vault, START + 100, START + 100 + 86_400, 0, DEPOSIT));
        vm.warp(START + 100 + 86_400);
        f.vault.executeCancellation();
        require(f.token.balanceOf(EMPLOYER) == DEPOSIT);
        require(f.token.balanceOf(EMPLOYEE) == 0);
        require(f.token.balanceOf(address(f.vault)) == 0);
        require(_withdrawnOf(f.vault) == 0);
        require(_isCancelled(f.vault));
    }

    function testWithdrawBeforeCliffReverts() external {
        CinderbrookFunctionalFixture memory f = _setup();
        vm.warp(START + 199);
        vm.prank(EMPLOYEE);
        try f.vault.withdraw(1) {
            revert("expected CliffNotReached");
        } catch (bytes memory reason) {
            _requireError(reason, IContract.CliffNotReached.selector);
        }
        require(f.vault.vested() == 0);
        require(_withdrawnOf(f.vault) == 0);
        require(f.token.balanceOf(EMPLOYEE) == 0);
        require(f.token.balanceOf(address(f.vault)) == DEPOSIT);
    }

    function testWithdrawValidatesCallerAmountAndAvailableSalary() external {
        CinderbrookFunctionalFixture memory f = _setup();
        vm.warp(CLIFF);
        vm.prank(OUTSIDER);
        try f.vault.withdraw(1) {
            revert("expected NotEmployee");
        } catch (bytes memory reason) {
            _requireError(reason, IContract.NotEmployee.selector);
        }
        vm.prank(EMPLOYEE);
        try f.vault.withdraw(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            _requireError(reason, IContract.ZeroAmount.selector);
        }
        vm.prank(EMPLOYEE);
        try f.vault.withdraw(200_001) {
            revert("expected ExceedsVested");
        } catch (bytes memory reason) {
            _requireError(reason, IContract.ExceedsVested.selector);
        }
        vm.prank(EMPLOYEE);
        f.vault.withdraw(200_000);
        vm.prank(EMPLOYEE);
        try f.vault.withdraw(1) {
            revert("expected NothingToWithdraw");
        } catch (bytes memory reason) {
            _requireError(reason, IContract.NothingToWithdraw.selector);
        }
        require(_withdrawnOf(f.vault) == 200_000);
        require(f.token.balanceOf(EMPLOYEE) == 200_000);
    }

    function testFundingRejectsWrongCallerZeroAmountAndRepeat() external {
        CinderbrookFunctionalFixture memory f = _empty();
        vm.prank(OUTSIDER);
        try f.vault.fund(DEPOSIT) {
            revert("expected NotEmployer");
        } catch (bytes memory reason) {
            _requireError(reason, IContract.NotEmployer.selector);
        }
        vm.prank(EMPLOYER);
        try f.vault.fund(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            _requireError(reason, IContract.ZeroAmount.selector);
        }
        f.token.mint(EMPLOYER, DEPOSIT);
        vm.prank(EMPLOYER);
        f.token.approve(address(f.vault), DEPOSIT);
        vm.prank(EMPLOYER);
        f.vault.fund(DEPOSIT);
        vm.prank(EMPLOYER);
        try f.vault.fund(DEPOSIT) {
            revert("expected AlreadyFunded");
        } catch (bytes memory reason) {
            _requireError(reason, IContract.AlreadyFunded.selector);
        }
        require(_depositOf(f.vault) == DEPOSIT);
    }

    function testUnfundedActionsRevert() external {
        CinderbrookFunctionalFixture memory f = _empty();
        vm.prank(EMPLOYEE);
        try f.vault.withdraw(1) {
            revert("expected NotFunded");
        } catch (bytes memory reason) {
            _requireError(reason, IContract.NotFunded.selector);
        }
        vm.prank(EMPLOYER);
        try f.vault.requestCancellation() {
            revert("expected NotFunded");
        } catch (bytes memory reason) {
            _requireError(reason, IContract.NotFunded.selector);
        }
        vm.prank(OUTSIDER);
        try f.vault.executeCancellation() {
            revert("expected NoCancellationRequest");
        } catch (bytes memory reason) {
            _requireError(reason, IContract.NoCancellationRequest.selector);
        }
    }

    function testCancellationDelayAndFinalStateReverts() external {
        CinderbrookFunctionalFixture memory f = _setup();
        vm.warp(START + 300);
        vm.prank(EMPLOYER);
        f.vault.requestCancellation();
        vm.prank(EMPLOYER);
        try f.vault.requestCancellation() {
            revert("expected CancellationPending");
        } catch (bytes memory reason) {
            _requireError(reason, IContract.CancellationPending.selector);
        }
        vm.prank(EMPLOYEE);
        try f.vault.withdraw(1) {
            revert("expected CancellationPending");
        } catch (bytes memory reason) {
            _requireError(reason, IContract.CancellationPending.selector);
        }
        vm.prank(OUTSIDER);
        try f.vault.executeCancellation() {
            revert("expected CancellationNotReady");
        } catch (bytes memory reason) {
            _requireError(reason, IContract.CancellationNotReady.selector);
        }
        vm.warp(START + 300 + 86_400);
        vm.prank(OUTSIDER);
        f.vault.executeCancellation();
        vm.prank(OUTSIDER);
        try f.vault.executeCancellation() {
            revert("expected AlreadyCancelled");
        } catch (bytes memory reason) {
            _requireError(reason, IContract.AlreadyCancelled.selector);
        }
        vm.prank(EMPLOYER);
        try f.vault.requestCancellation() {
            revert("expected AlreadyCancelled");
        } catch (bytes memory reason) {
            _requireError(reason, IContract.AlreadyCancelled.selector);
        }
        vm.prank(EMPLOYEE);
        try f.vault.withdraw(1) {
            revert("expected AlreadyCancelled");
        } catch (bytes memory reason) {
            _requireError(reason, IContract.AlreadyCancelled.selector);
        }
        require(_isCancelled(f.vault));
    }

    function _empty() private returns (CinderbrookFunctionalFixture memory fixture) {
        fixture.token = new CinderbrookFunctionalToken();
        fixture.vault = new CinderbrookPayrollVault(
            address(fixture.token),
            EMPLOYER,
            EMPLOYEE,
            START,
            CLIFF,
            TERM
        );
    }

    function _setup() private returns (CinderbrookFunctionalFixture memory fixture) {
        fixture = _empty();
        fixture.token.mint(EMPLOYER, DEPOSIT);
        vm.prank(EMPLOYER);
        fixture.token.approve(address(fixture.vault), DEPOSIT);
        vm.prank(EMPLOYER);
        fixture.vault.fund(DEPOSIT);
    }

    function _depositOf(CinderbrookPayrollVault vault) private view returns (uint256 value) {
        (value, , , , , ) = vault.schedule();
    }

    function _withdrawnOf(CinderbrookPayrollVault vault) private view returns (uint256 value) {
        (, , , , value, ) = vault.schedule();
    }

    function _isCancelled(CinderbrookPayrollVault vault) private view returns (bool flag) {
        (, , , , , flag) = vault.schedule();
    }

    function _cancellationMatches(
        CinderbrookPayrollVault vault,
        uint64 effectiveAt,
        uint64 readyAt,
        uint256 employeeDue,
        uint256 employerDue
    ) private view returns (bool) {
        (
            uint64 actualEffectiveAt,
            uint64 actualReadyAt,
            uint256 actualEmployeeDue,
            uint256 actualEmployerDue
        ) = vault.cancellation();
        return actualEffectiveAt == effectiveAt && actualReadyAt == readyAt &&
            actualEmployeeDue == employeeDue && actualEmployerDue == employerDue;
    }

    function _requireError(bytes memory reason, bytes4 selector) private pure {
        require(
            keccak256(reason) == keccak256(abi.encodeWithSelector(selector)),
            "unexpected custom error"
        );
    }
}
