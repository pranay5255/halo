// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FernhollowStreamVault} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract PayToken {
    string public name = "PayToken";
    string public symbol = "PAY";
    uint8 public decimals = 18;
    mapping(address => uint256) private balances;
    mapping(address => mapping(address => uint256)) private allowances;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowances[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balances[msg.sender] -= amount;
        balances[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowances[from][msg.sender] -= amount;
        balances[from] -= amount;
        balances[to] += amount;
        return true;
    }
}

contract RejectDepositToken {
    function transfer(address, uint256) external pure returns (bool) {
        return true;
    }

    function transferFrom(address, address, uint256) external pure returns (bool) {
        return false;
    }

    function balanceOf(address) external pure returns (uint256) {
        return 0;
    }
}

contract FernhollowStreamVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Contributed(address indexed account, uint256 amount);
    event Claimed(address indexed employee, uint256 amount);
    event Cancelled(uint256 vestedPaid, uint256 totalRefunded);
    event Refunded(address indexed account, uint256 amount);

    struct Setup {
        PayToken token;
        FernhollowStreamVault vault;
        address employer;
        address employee;
        address funder;
        uint256 capAmount;
    }

    function _setup(uint64 term, uint256 capAmount) private returns (Setup memory s) {
        s.token = new PayToken();
        s.employer = address(0xE0);
        s.employee = address(0xE1);
        s.funder = address(0xF1);
        s.capAmount = capAmount;
        s.vault = new FernhollowStreamVault(address(s.token), s.employer, s.employee, term, capAmount);
        s.token.mint(s.funder, 10_000_000e18);
        vm.prank(s.funder);
        s.token.approve(address(s.vault), type(uint256).max);
    }

    function testContributeRecordsAndEmits() external {
        Setup memory s = _setup(uint64(100 days), 1000e18);
        vm.expectEmit(true, false, false, true, address(s.vault));
        emit Contributed(s.funder, 400e18);
        vm.prank(s.funder);
        s.vault.contribute(400e18);
        require(s.vault.contributedOf(s.funder) == 400e18, "contribution not recorded");
        require(s.vault.totalContributed() == 400e18, "total wrong");
        require(s.token.balanceOf(address(s.vault)) == 400e18, "tokens not moved");
        require(s.vault.cap() == 1000e18, "cap wrong");
    }

    function testCapAppliesPerAccount() external {
        Setup memory s = _setup(uint64(100 days), 1000e18);
        vm.prank(s.funder);
        s.vault.contribute(s.capAmount);
        s.token.mint(address(this), s.capAmount);
        s.token.approve(address(s.vault), s.capAmount);
        s.vault.contribute(s.capAmount);
        vm.prank(s.funder);
        try s.vault.contribute(1) { revert("expected CapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector)));
        }
        require(s.vault.totalContributed() == 2000e18, "total wrong");
        require(s.vault.contributedOf(address(this)) == 1000e18, "second account wrong");
    }

    function testZeroContributionReverts() external {
        Setup memory s = _setup(uint64(100 days), 1000e18);
        vm.prank(s.funder);
        try s.vault.contribute(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(s.vault.totalContributed() == 0, "nothing recorded");
    }

    function testRejectedDepositTransferReverts() external {
        RejectDepositToken token = new RejectDepositToken();
        FernhollowStreamVault vault = new FernhollowStreamVault(address(token), address(0xE0), address(0xE1), uint64(100 days), 1000e18);
        try vault.contribute(100e18) { revert("expected TransferFailed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)));
        }
        require(vault.totalContributed() == 0, "failed deposit recorded");
    }

    function testClaimBeforeCliffReverts() external {
        Setup memory s = _setup(uint64(100 days), 1000e18);
        vm.prank(s.funder);
        s.vault.contribute(800e18);
        vm.warp(block.timestamp + 25 days);
        require(s.vault.vested() == 0, "vested before cliff");
        vm.prank(s.employee);
        try s.vault.claim() { revert("expected NothingToClaim"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NothingToClaim.selector)));
        }
        require(s.vault.paidOut() == 0, "paid before cliff");
    }

    function testClaimAfterCliffPaysProRata() external {
        Setup memory s = _setup(uint64(100 days), 1000e18);
        vm.prank(s.funder);
        s.vault.contribute(1000e18);
        vm.warp(block.timestamp + 75 days);
        require(s.vault.vested() == 750e18, "vested wrong");
        vm.expectEmit(true, false, false, true, address(s.vault));
        emit Claimed(s.employee, 750e18);
        vm.prank(s.employee);
        s.vault.claim();
        require(s.token.balanceOf(s.employee) == 750e18, "employee underpaid");
        require(s.vault.paidOut() == 750e18, "paidOut wrong");
    }

    function testCancelSplitsRemainderProRata() external {
        Setup memory s = _setup(uint64(100 days), 1000e18);
        vm.prank(s.funder);
        s.vault.contribute(600e18);
        s.token.mint(address(this), 400e18);
        s.token.approve(address(s.vault), 400e18);
        s.vault.contribute(400e18);
        vm.warp(block.timestamp + 75 days);
        vm.expectEmit(true, false, false, true, address(s.vault));
        emit Refunded(s.funder, 150e18);
        vm.prank(s.employer);
        s.vault.cancel();
        require(s.token.balanceOf(s.employee) == 750e18, "employee share wrong");
        require(s.token.balanceOf(s.funder) == 10_000_000e18 - 450e18, "first refund wrong");
        require(s.token.balanceOf(address(this)) == 100e18, "second refund wrong");
        require(s.vault.isCancelled(), "not cancelled");
        require(s.vault.vested() == 750e18, "frozen vested wrong");
        require(s.vault.paidOut() == 750e18, "paidOut wrong");
    }

    function testAccessGuardsAndDoubleCancelRevert() external {
        Setup memory s = _setup(uint64(100 days), 1000e18);
        vm.prank(s.funder);
        s.vault.contribute(500e18);
        vm.warp(block.timestamp + 25 days);
        vm.prank(address(0x1234));
        try s.vault.cancel() { revert("expected NotEmployer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotEmployer.selector)));
        }
        vm.prank(address(0x5678));
        try s.vault.claim() { revert("expected NotEmployee"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotEmployee.selector)));
        }
        vm.prank(s.employer);
        s.vault.cancel();
        require(s.token.balanceOf(s.funder) == 10_000_000e18, "pre-cliff refund wrong");
        vm.prank(s.employer);
        try s.vault.cancel() { revert("expected AlreadyCancelled"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyCancelled.selector)));
        }
        vm.prank(s.employee);
        try s.vault.claim() { revert("expected NothingToClaim"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NothingToClaim.selector)));
        }
    }
}
