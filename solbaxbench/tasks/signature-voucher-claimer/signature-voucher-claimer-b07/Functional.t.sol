// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {TarnVoucherMilestoneClaimer} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function prank(address sender) external;
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function addr(uint256 privateKey) external returns (address);
    function warp(uint256 newTimestamp) external;
}

contract MockToken is IERC20 {
    mapping(address => uint256) private balances;
    mapping(address => mapping(address => uint256)) private allowances;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowances[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external override returns (bool) {
        uint256 bal = balances[msg.sender];
        if (bal < amount) return false;
        balances[msg.sender] = bal - amount;
        balances[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external override returns (bool) {
        uint256 bal = balances[from];
        if (bal < amount) return false;
        uint256 allowed = allowances[from][msg.sender];
        if (allowed < amount) return false;
        allowances[from][msg.sender] = allowed - amount;
        balances[from] = bal - amount;
        balances[to] += amount;
        return true;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return balances[account];
    }
}

contract TarnVoucherMilestoneClaimerFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event AllocationFunded(address indexed from, uint256 amount);
    event MilestoneRecorded(uint256 indexed milestoneId, address indexed officer);
    event VoucherClaimed(uint256 indexed voucherId, address indexed recipient, uint256 amount, uint256 milestoneId);

    uint256 private constant ISSUER_KEY = 0xA11CE;

    function _deploy() private returns (MockToken token, TarnVoucherMilestoneClaimer claimer, address issuer) {
        token = new MockToken();
        issuer = vm.addr(ISSUER_KEY);
        claimer = new TarnVoucherMilestoneClaimer(IERC20(address(token)), issuer, address(this), 1000);
    }

    function _sign(
        TarnVoucherMilestoneClaimer claimer,
        uint256 voucherId,
        address recipient,
        uint256 amount,
        uint256 milestoneId,
        uint256 deadline
    ) private returns (uint8 v, bytes32 r, bytes32 s) {
        bytes32 digest = claimer.voucherDigest(voucherId, recipient, amount, milestoneId, deadline);
        return vm.sign(ISSUER_KEY, digest);
    }

    function testFundAllocationPullsTokensAndEmits() external {
        (MockToken token, TarnVoucherMilestoneClaimer claimer, ) = _deploy();
        token.mint(address(this), 500);
        token.approve(address(claimer), 500);
        vm.expectEmit(true, false, false, true, address(claimer));
        emit AllocationFunded(address(this), 500);
        claimer.fundAllocation(500);
        require(token.balanceOf(address(claimer)) == 500);
        require(claimer.totalAllocated() == 0);
    }

    function testZeroFundAllocationReverts() external {
        (, TarnVoucherMilestoneClaimer claimer, ) = _deploy();
        try claimer.fundAllocation(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testOfficerRecordsMilestoneAndDuplicateReverts() external {
        (, TarnVoucherMilestoneClaimer claimer, ) = _deploy();
        vm.expectEmit(true, true, false, true, address(claimer));
        emit MilestoneRecorded(7, address(this));
        claimer.recordMilestone(7);
        require(claimer.milestoneMet(7));
        try claimer.recordMilestone(7) { revert("expected MilestoneAlreadyRecorded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneAlreadyRecorded.selector)));
        }
    }

    function testClaimAfterMilestonePaysRecipientAndEmits() external {
        (MockToken token, TarnVoucherMilestoneClaimer claimer, ) = _deploy();
        token.mint(address(this), 1000);
        token.approve(address(claimer), 1000);
        claimer.fundAllocation(1000);
        claimer.recordMilestone(1);

        address recipient = address(0xBEEF);
        uint256 voucherId = 42;
        uint256 amount = 300;
        uint256 deadline = block.timestamp + 1 days;
        (uint8 v, bytes32 r, bytes32 s) = _sign(claimer, voucherId, recipient, amount, 1, deadline);

        vm.prank(recipient);
        vm.expectEmit(true, true, false, true, address(claimer));
        emit VoucherClaimed(voucherId, recipient, amount, 1);
        claimer.claimVoucher(voucherId, recipient, amount, 1, deadline, v, r, s);

        require(token.balanceOf(recipient) == amount);
        require(claimer.totalAllocated() == amount);
        require(claimer.voucherUsed(voucherId));
    }

    function testTwoRecipientsClaimSeparateVouchers() external {
        (MockToken token, TarnVoucherMilestoneClaimer claimer, ) = _deploy();
        token.mint(address(this), 1000);
        token.approve(address(claimer), 1000);
        claimer.fundAllocation(1000);
        claimer.recordMilestone(2);

        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        uint256 deadline = block.timestamp + 1 days;

        (uint8 v1, bytes32 r1, bytes32 s1) = _sign(claimer, 11, alice, 100, 2, deadline);
        vm.prank(alice);
        claimer.claimVoucher(11, alice, 100, 2, deadline, v1, r1, s1);

        (uint8 v2, bytes32 r2, bytes32 s2) = _sign(claimer, 12, bob, 250, 2, deadline);
        vm.prank(bob);
        claimer.claimVoucher(12, bob, 250, 2, deadline, v2, r2, s2);

        require(token.balanceOf(alice) == 100);
        require(token.balanceOf(bob) == 250);
        require(claimer.totalAllocated() == 350);
    }

    function testClaimBeforeMilestoneReverts() external {
        (MockToken token, TarnVoucherMilestoneClaimer claimer, ) = _deploy();
        token.mint(address(this), 1000);
        token.approve(address(claimer), 1000);
        claimer.fundAllocation(1000);

        address recipient = address(0xCAFE);
        uint256 deadline = block.timestamp + 1 days;
        (uint8 v, bytes32 r, bytes32 s) = _sign(claimer, 99, recipient, 100, 3, deadline);

        vm.prank(recipient);
        try claimer.claimVoucher(99, recipient, 100, 3, deadline, v, r, s) { revert("expected MilestoneNotMet"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneNotMet.selector)));
        }
        require(token.balanceOf(recipient) == 0);
    }

    function testClaimRejectsWrongRecipient() external {
        (MockToken token, TarnVoucherMilestoneClaimer claimer, ) = _deploy();
        token.mint(address(this), 1000);
        token.approve(address(claimer), 1000);
        claimer.fundAllocation(1000);
        claimer.recordMilestone(4);

        address intended = address(0x1234);
        address caller = address(0x5678);
        uint256 deadline = block.timestamp + 1 days;
        (uint8 v, bytes32 r, bytes32 s) = _sign(claimer, 5, intended, 100, 4, deadline);

        vm.prank(caller);
        try claimer.claimVoucher(5, intended, 100, 4, deadline, v, r, s) { revert("expected NotRecipient"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotRecipient.selector)));
        }
    }

    function testClaimRejectsExpiredVoucher() external {
        (MockToken token, TarnVoucherMilestoneClaimer claimer, ) = _deploy();
        token.mint(address(this), 1000);
        token.approve(address(claimer), 1000);
        claimer.fundAllocation(1000);
        claimer.recordMilestone(5);

        address recipient = address(0x7777);
        uint256 deadline = block.timestamp + 10;
        (uint8 v, bytes32 r, bytes32 s) = _sign(claimer, 6, recipient, 100, 5, deadline);
        vm.warp(deadline + 1);

        vm.prank(recipient);
        try claimer.claimVoucher(6, recipient, 100, 5, deadline, v, r, s) { revert("expected VoucherExpired"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.VoucherExpired.selector)));
        }
    }

    function testClaimRejectsReusedVoucher() external {
        (MockToken token, TarnVoucherMilestoneClaimer claimer, ) = _deploy();
        token.mint(address(this), 1000);
        token.approve(address(claimer), 1000);
        claimer.fundAllocation(1000);
        claimer.recordMilestone(6);

        address recipient = address(0x8888);
        uint256 deadline = block.timestamp + 1 days;
        (uint8 v, bytes32 r, bytes32 s) = _sign(claimer, 7, recipient, 100, 6, deadline);
        vm.prank(recipient);
        claimer.claimVoucher(7, recipient, 100, 6, deadline, v, r, s);

        vm.prank(recipient);
        try claimer.claimVoucher(7, recipient, 100, 6, deadline, v, r, s) { revert("expected VoucherAlreadyUsed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.VoucherAlreadyUsed.selector)));
        }
    }

    function testClaimRejectsOverAllocation() external {
        MockToken token = new MockToken();
        address issuer = vm.addr(ISSUER_KEY);
        TarnVoucherMilestoneClaimer claimer = new TarnVoucherMilestoneClaimer(IERC20(address(token)), issuer, address(this), 100);
        token.mint(address(this), 1000);
        token.approve(address(claimer), 1000);
        claimer.fundAllocation(1000);
        claimer.recordMilestone(7);

        address recipient = address(0x9999);
        uint256 deadline = block.timestamp + 1 days;
        (uint8 v, bytes32 r, bytes32 s) = _sign(claimer, 8, recipient, 101, 7, deadline);

        vm.prank(recipient);
        try claimer.claimVoucher(8, recipient, 101, 7, deadline, v, r, s) { revert("expected AllocationExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AllocationExceeded.selector)));
        }
        require(token.balanceOf(recipient) == 0);
        require(claimer.totalAllocated() == 0);
    }

    function testClaimRejectsInvalidSignature() external {
        (MockToken token, TarnVoucherMilestoneClaimer claimer, ) = _deploy();
        token.mint(address(this), 1000);
        token.approve(address(claimer), 1000);
        claimer.fundAllocation(1000);
        claimer.recordMilestone(8);

        address recipient = address(0xAAAA);
        uint256 deadline = block.timestamp + 1 days;
        bytes32 digest = claimer.voucherDigest(9, recipient, 100, 8, deadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(0xBAD, digest);

        vm.prank(recipient);
        try claimer.claimVoucher(9, recipient, 100, 8, deadline, v, r, s) { revert("expected InvalidSignature"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
    }
}
