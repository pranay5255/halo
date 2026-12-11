// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {HazelFlashMintDesk} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract DeskToken {
    mapping(address => uint256) public bal;

    function mint(address to, uint256 amount) external {
        bal[to] += amount;
    }

    function balanceOf(address account) external view returns (uint256) {
        return bal[account];
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        bal[msg.sender] -= amount;
        bal[to] += amount;
        return true;
    }
}

contract HonestBorrower {
    IERC20 private token;
    IContract private desk;

    constructor(address token_, address desk_) {
        token = IERC20(token_);
        desk = IContract(desk_);
    }

    function request(uint256 amount) external {
        desk.requestFlash(amount);
    }

    function execute() external {
        desk.executeFlash();
    }

    function borrow(uint256 amount) external {
        desk.requestFlash(amount);
        desk.executeFlash();
    }

    function onFlashMint(uint256 amount, uint256 fee) external {
        token.transfer(address(desk), amount + fee);
    }
}

contract ShortBorrower {
    IERC20 private token;
    IContract private desk;

    constructor(address token_, address desk_) {
        token = IERC20(token_);
        desk = IContract(desk_);
    }

    function borrow(uint256 amount) external {
        desk.requestFlash(amount);
        desk.executeFlash();
    }

    function onFlashMint(uint256 amount, uint256 fee) external {
        fee;
        token.transfer(address(desk), amount);
    }
}

contract HazelFlashMintDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant treasury = address(0xC0FFEE);

    DeskToken private token;
    HazelFlashMintDesk private desk;
    HonestBorrower private borrower;

    event FlashRequested(address indexed account, uint256 amount, uint64 executableAt);
    event RequestCancelled(address indexed account);
    event FlashSettled(address indexed account, uint256 amount, uint256 fee);
    event FeesSwept(address indexed treasury, uint256 amount);
    event PauseChanged(bool paused);

    function setUp() external {
        token = new DeskToken();
        desk = new HazelFlashMintDesk(address(token), treasury, 0, 100);
        token.mint(address(desk), 10000 ether);
        borrower = new HonestBorrower(address(token), address(desk));
        token.mint(address(borrower), 5000 ether);
    }

    function pendingAmount(address account) private view returns (uint256) {
        (uint256 amount, ) = desk.pendingRequest(account);
        return amount;
    }

    function testRequestRecordsPendingAndEmits() external {
        vm.expectEmit(true, true, false, true, address(desk));
        emit FlashRequested(address(borrower), 1000 ether, uint64(block.timestamp));
        vm.prank(address(borrower));
        desk.requestFlash(1000 ether);
        require(pendingAmount(address(borrower)) == 1000 ether);
        require(desk.feeBalance() == 0);
    }

    function testExecuteSettlesWithFeeAndEmits() external {
        uint256 fee = desk.flashFee(1000 ether);
        vm.expectEmit(true, true, false, true, address(desk));
        emit FlashSettled(address(borrower), 1000 ether, fee);
        borrower.borrow(1000 ether);
        require(fee == 10 ether);
        require(desk.feeBalance() == fee);
        require(token.balanceOf(address(desk)) == 10010 ether);
        require(pendingAmount(address(borrower)) == 0);
    }

    function testTimelockBlocksEarlyExecution() external {
        HazelFlashMintDesk delayed = new HazelFlashMintDesk(address(token), treasury, 100, 100);
        HonestBorrower lateBorrower = new HonestBorrower(address(token), address(delayed));
        token.mint(address(delayed), 10000 ether);
        token.mint(address(lateBorrower), 5000 ether);
        vm.prank(address(lateBorrower));
        delayed.requestFlash(1000 ether);
        vm.prank(address(lateBorrower));
        try delayed.executeFlash() {
            revert("expected TooEarly");
        } catch (bytes memory reason) {
            require(bytes4(reason) == IContract.TooEarly.selector);
        }
        vm.warp(block.timestamp + 100);
        vm.prank(address(lateBorrower));
        delayed.executeFlash();
        require(delayed.feeBalance() == 10 ether);
        require(token.balanceOf(address(delayed)) == 10010 ether);
    }

    function testCancelRequestRemovesIt() external {
        vm.prank(address(borrower));
        desk.requestFlash(1000 ether);
        vm.expectEmit(true, false, false, false, address(desk));
        emit RequestCancelled(address(borrower));
        vm.prank(address(borrower));
        desk.cancelRequest();
        require(pendingAmount(address(borrower)) == 0);
        vm.prank(address(borrower));
        try desk.cancelRequest() {
            revert("expected NoRequest");
        } catch (bytes memory reason) {
            require(bytes4(reason) == IContract.NoRequest.selector);
        }
    }

    function testSecondRequestWhilePendingReverts() external {
        vm.prank(address(borrower));
        desk.requestFlash(1000 ether);
        vm.prank(address(borrower));
        try desk.requestFlash(500 ether) {
            revert("expected RequestPending");
        } catch (bytes memory reason) {
            require(bytes4(reason) == IContract.RequestPending.selector);
        }
        require(pendingAmount(address(borrower)) == 1000 ether);
    }

    function testPrincipalOnlyRepaymentReverts() external {
        ShortBorrower shorty = new ShortBorrower(address(token), address(desk));
        token.mint(address(shorty), 1000 ether);
        try shorty.borrow(1000 ether) {
            revert("expected InsufficientRepayment");
        } catch (bytes memory reason) {
            require(bytes4(reason) == IContract.InsufficientRepayment.selector);
        }
        require(desk.feeBalance() == 0);
        require(token.balanceOf(address(desk)) == 10000 ether);
    }

    function testSweepFeesSendsPoolToTreasury() external {
        borrower.borrow(1000 ether);
        vm.expectEmit(true, false, false, true, address(desk));
        emit FeesSwept(treasury, 10 ether);
        desk.sweepFees();
        require(token.balanceOf(treasury) == 10 ether);
        require(desk.feeBalance() == 0);
    }

    function testSweepByNonOwnerReverts() external {
        vm.prank(address(borrower));
        try desk.sweepFees() {
            revert("expected NotOwner");
        } catch (bytes memory reason) {
            require(bytes4(reason) == IContract.NotOwner.selector);
        }
    }

    function testPauseBlocksRequestAndExecution() external {
        vm.expectEmit(false, false, false, true, address(desk));
        emit PauseChanged(true);
        desk.setPaused(true);
        vm.prank(address(borrower));
        try desk.requestFlash(1000 ether) {
            revert("expected Paused");
        } catch (bytes memory reason) {
            require(bytes4(reason) == IContract.Paused.selector);
        }
        desk.setPaused(false);
        vm.prank(address(borrower));
        desk.requestFlash(1000 ether);
        require(pendingAmount(address(borrower)) == 1000 ether);
    }

    function testSetPausedByNonOwnerReverts() external {
        vm.prank(address(borrower));
        try desk.setPaused(true) {
            revert("expected NotOwner");
        } catch (bytes memory reason) {
            require(bytes4(reason) == IContract.NotOwner.selector);
        }
    }

    function testZeroAmountRequestReverts() external {
        try desk.requestFlash(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(bytes4(reason) == IContract.ZeroAmount.selector);
        }
    }

    function testConstructorRejectsHighFee() external {
        try new HazelFlashMintDesk(address(token), treasury, 0, 501) {
            revert("expected FeeTooHigh");
        } catch (bytes memory reason) {
            require(bytes4(reason) == IContract.FeeTooHigh.selector);
        }
    }
}
