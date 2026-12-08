// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PinecrestFlashDesk} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract DeskTestToken {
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
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract DeskTestBorrower {
    PinecrestFlashDesk private immutable desk;
    DeskTestToken private immutable asset;
    uint256 public observedAmount;
    uint256 public observedFee;
    bool public sawCleared;
    bool public sawBusy;

    constructor(PinecrestFlashDesk desk_, DeskTestToken asset_) {
        desk = desk_;
        asset = asset_;
    }

    function requestLoan(uint256 amount) external {
        desk.request(amount);
    }

    function executeLoan() external {
        desk.execute();
    }

    function onFlashLoan(address token_, uint256 amount, uint256 fee) external {
        require(msg.sender == address(desk) && token_ == address(asset));
        observedAmount = amount;
        observedFee = fee;
        sawCleared = desk.pending(address(this)) == 0;
        try desk.request(1) {} catch (bytes memory reason) {
            sawBusy = keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Busy.selector));
        }
        asset.approve(address(desk), amount + fee);
    }
}

contract PinecrestFlashDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Requested(address indexed borrower, uint256 amount);
    event Executed(address indexed borrower, uint256 amount, uint256 fee);

    function testRequestEmitsAndRecords() external {
        DeskTestToken asset = new DeskTestToken();
        PinecrestFlashDesk desk = new PinecrestFlashDesk(address(asset));
        vm.expectEmit(true, false, false, true, address(desk));
        emit Requested(address(this), 125);
        desk.request(125);
        require(desk.pending(address(this)) == 125);
        require(desk.token() == address(asset));
    }

    function testExecuteTransfersAndCollectsRoundedFee() external {
        DeskTestToken asset = new DeskTestToken();
        PinecrestFlashDesk desk = new PinecrestFlashDesk(address(asset));
        DeskTestBorrower borrower = new DeskTestBorrower(desk, asset);
        asset.mint(address(desk), 1000);
        asset.mint(address(borrower), 2);
        borrower.requestLoan(101);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Executed(address(borrower), 101, 2);
        borrower.executeLoan();
        require(asset.balanceOf(address(desk)) == 1002);
        require(asset.balanceOf(address(borrower)) == 0);
        require(borrower.observedAmount() == 101 && borrower.observedFee() == 2);
        require(borrower.sawCleared() && borrower.sawBusy());
        require(desk.pending(address(borrower)) == 0);
    }

    function testSeparateActorsHaveIndependentRequests() external {
        DeskTestToken asset = new DeskTestToken();
        PinecrestFlashDesk desk = new PinecrestFlashDesk(address(asset));
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.prank(alice);
        desk.request(12);
        vm.prank(bob);
        desk.request(34);
        require(desk.pending(alice) == 12 && desk.pending(bob) == 34);
        require(desk.pending(address(this)) == 0);
    }

    function testZeroTokenReverts() external {
        vm.expectRevert(IContract.InvalidToken.selector);
        new PinecrestFlashDesk(address(0));
    }

    function testZeroRequestReverts() external {
        PinecrestFlashDesk desk = new PinecrestFlashDesk(address(new DeskTestToken()));
        vm.expectRevert(IContract.ZeroAmount.selector);
        desk.request(0);
    }

    function testDuplicateRequestReverts() external {
        PinecrestFlashDesk desk = new PinecrestFlashDesk(address(new DeskTestToken()));
        desk.request(10);
        vm.expectRevert(IContract.PendingRequest.selector);
        desk.request(20);
        require(desk.pending(address(this)) == 10);
    }

    function testExecuteWithoutRequestReverts() external {
        PinecrestFlashDesk desk = new PinecrestFlashDesk(address(new DeskTestToken()));
        vm.expectRevert(IContract.NoRequest.selector);
        desk.execute();
    }

    function testExactPercentageFeeAndNewRequest() external {
        DeskTestToken asset = new DeskTestToken();
        PinecrestFlashDesk desk = new PinecrestFlashDesk(address(asset));
        DeskTestBorrower borrower = new DeskTestBorrower(desk, asset);
        asset.mint(address(desk), 500);
        asset.mint(address(borrower), 1);
        borrower.requestLoan(100);
        borrower.executeLoan();
        require(borrower.observedFee() == 1);
        borrower.requestLoan(50);
        require(desk.pending(address(borrower)) == 50);
    }
}
