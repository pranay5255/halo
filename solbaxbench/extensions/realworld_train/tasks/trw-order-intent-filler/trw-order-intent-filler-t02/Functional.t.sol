// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CobaltIntentFillDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address msgSender) external;
    function warp(uint256 newTimestamp) external;
    function expectRevert(bytes4 revertData) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract DeskToken {
    mapping(address => uint256) private balances;
    mapping(address => mapping(address => uint256)) private allowed;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowed[msg.sender][spender] = amount;
        return true;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balances[msg.sender] >= amount, "balance");
        balances[msg.sender] -= amount;
        balances[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 current = allowed[from][msg.sender];
        if (current != type(uint256).max) {
            require(current >= amount, "allowance");
            allowed[from][msg.sender] = current - amount;
        }
        require(balances[from] >= amount, "balance");
        balances[from] -= amount;
        balances[to] += amount;
        return true;
    }
}

contract CobaltIntentFillDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant MAKER_KEY = 0xA11CE;

    address private maker;
    address private solver;
    address private secondSolver;
    address private other;
    address private feeRecipient;
    DeskToken private inputToken;
    DeskToken private outputToken;
    CobaltIntentFillDesk private desk;
    IContract.Order private order;
    bytes32 private digest;
    uint8 private v;
    bytes32 private r;
    bytes32 private s;

    event FillRequested(
        bytes32 indexed digest,
        address indexed solver,
        uint256 requestedInput,
        uint256 outputEscrow
    );
    event FillExecuted(
        bytes32 indexed digest,
        address indexed solver,
        uint256 receivedInput,
        uint256 makerPaid,
        uint256 feePaid,
        uint256 outputRefunded
    );
    event FillCancelled(
        bytes32 indexed digest,
        address indexed solver,
        uint256 outputReturned,
        uint256 bondReturned
    );
    event FeesWithdrawn(address indexed token, uint256 amount);

    function setUp() external {
        maker = vm.addr(MAKER_KEY);
        solver = address(0x1001);
        secondSolver = address(0x1002);
        other = address(0x1003);
        feeRecipient = address(0x1004);
        inputToken = new DeskToken();
        outputToken = new DeskToken();
        desk = new CobaltIntentFillDesk(feeRecipient, 1 ether);

        inputToken.mint(maker, 1000);
        outputToken.mint(solver, 5000);
        outputToken.mint(secondSolver, 5000);
        vm.deal(solver, 5 ether);
        vm.deal(secondSolver, 5 ether);

        vm.prank(maker);
        inputToken.approve(address(desk), type(uint256).max);
        vm.prank(solver);
        outputToken.approve(address(desk), type(uint256).max);
        vm.prank(secondSolver);
        outputToken.approve(address(desk), type(uint256).max);

        order = IContract.Order({
            maker: maker,
            inputToken: address(inputToken),
            outputToken: address(outputToken),
            amountIn: 1000,
            amountOut: 2000,
            nonce: 7,
            deadline: uint64(block.timestamp + 1 days)
        });
        _signOrder();
    }

    function testPartialFillEmitsAndSettles() external {
        vm.expectEmit(true, true, false, true, address(desk));
        emit FillRequested(digest, solver, 400, 800);
        _request(400);

        vm.expectEmit(true, true, false, true, address(desk));
        emit FillExecuted(digest, solver, 400, 792, 8, 0);
        _execute();

        require(outputToken.balanceOf(maker) == 792);
        require(inputToken.balanceOf(solver) == 400);
        require(outputToken.balanceOf(solver) == 4200);
        require(outputToken.balanceOf(address(desk)) == 8);
        require(desk.filledAmount(digest) == 400);
        require(!desk.orderComplete(digest));
        require(desk.accruedFees(address(outputToken)) == 8);
        require(solver.balance == 5 ether);
        require(!_hasPending());
    }

    function testTwoSolversFinishOrder() external {
        _request(400);
        _execute();
        _requestFor(secondSolver, 600);
        vm.prank(secondSolver);
        desk.executeFill(digest);

        require(desk.filledAmount(digest) == 1000);
        require(desk.orderComplete(digest));
        require(outputToken.balanceOf(maker) == 1980);
        require(inputToken.balanceOf(solver) == 400);
        require(inputToken.balanceOf(secondSolver) == 600);
        require(outputToken.balanceOf(secondSolver) == 3800);
        require(desk.accruedFees(address(outputToken)) == 20);
        require(secondSolver.balance == 5 ether);
    }

    function testCancellationReturnsEscrowAndBond() external {
        _request(250);
        require(outputToken.balanceOf(solver) == 4500);
        require(solver.balance == 4 ether);

        vm.prank(solver);
        vm.expectEmit(true, true, false, true, address(desk));
        emit FillCancelled(digest, solver, 500, 1 ether);
        desk.cancelFill(digest);

        require(outputToken.balanceOf(solver) == 5000);
        require(solver.balance == 5 ether);
        require(desk.filledAmount(digest) == 0);
        require(!_hasPending());
    }

    function testExpiredRequestReverts() external {
        vm.warp(uint256(order.deadline) + 1);
        vm.prank(solver);
        vm.expectRevert(IContract.Expired.selector);
        desk.requestFill{value: 1 ether}(order, 100, v, r, s);
        require(!_hasPending());
    }

    function testExpiredExecutionCanBeCancelled() external {
        _request(100);
        vm.warp(uint256(order.deadline) + 1);
        vm.prank(solver);
        vm.expectRevert(IContract.Expired.selector);
        desk.executeFill(digest);

        vm.prank(solver);
        desk.cancelFill(digest);
        require(outputToken.balanceOf(solver) == 5000);
        require(solver.balance == 5 ether);
        require(desk.filledAmount(digest) == 0);
    }

    function testChangedOrderInvalidatesSignature() external {
        order.nonce = 8;
        vm.prank(solver);
        vm.expectRevert(IContract.InvalidSignature.selector);
        desk.requestFill{value: 1 ether}(order, 100, v, r, s);
    }

    function testIncorrectBondReverts() external {
        vm.prank(solver);
        vm.expectRevert(IContract.IncorrectBond.selector);
        desk.requestFill{value: 0.5 ether}(order, 100, v, r, s);
        require(!_hasPending());
    }

    function testZeroFillReverts() external {
        vm.prank(solver);
        vm.expectRevert(IContract.ZeroFill.selector);
        desk.requestFill{value: 1 ether}(order, 0, v, r, s);
    }

    function testOverFillReverts() external {
        vm.prank(solver);
        vm.expectRevert(IContract.OverFill.selector);
        desk.requestFill{value: 1 ether}(order, 1001, v, r, s);
    }

    function testActiveFillBlocksAnotherRequest() external {
        _request(100);
        vm.prank(solver);
        vm.expectRevert(IContract.FillPending.selector);
        desk.requestFill{value: 1 ether}(order, 100, v, r, s);
        require(outputToken.balanceOf(solver) == 4800);
    }

    function testOnlyRecordedSolverCanSettle() external {
        _request(100);
        vm.prank(other);
        vm.expectRevert(IContract.NotSolver.selector);
        desk.executeFill(digest);
        vm.prank(other);
        vm.expectRevert(IContract.NotSolver.selector);
        desk.cancelFill(digest);

        _execute();
        require(desk.filledAmount(digest) == 100);
        require(outputToken.balanceOf(maker) == 198);
    }

    function testFeeWithdrawalAccessAndPayout() external {
        _request(400);
        _execute();

        vm.prank(other);
        vm.expectRevert(IContract.NotFeeRecipient.selector);
        desk.withdrawFees(address(outputToken));

        vm.prank(feeRecipient);
        vm.expectEmit(true, false, false, true, address(desk));
        emit FeesWithdrawn(address(outputToken), 8);
        desk.withdrawFees(address(outputToken));
        require(outputToken.balanceOf(feeRecipient) == 8);
        require(desk.accruedFees(address(outputToken)) == 0);

        vm.prank(feeRecipient);
        vm.expectRevert(IContract.NoFees.selector);
        desk.withdrawFees(address(outputToken));
    }

    function testCompletedOrderRejectsAnotherRequest() external {
        _request(1000);
        _execute();
        require(desk.orderComplete(digest));

        vm.prank(solver);
        vm.expectRevert(IContract.OrderComplete.selector);
        desk.requestFill{value: 1 ether}(order, 1, v, r, s);
        require(desk.filledAmount(digest) == 1000);
    }

    function testEscrowRoundsUpAndExecutionRoundsDown() external {
        order.amountIn = 3;
        order.amountOut = 10;
        order.nonce = 9;
        _signOrder();
        _request(1);
        _execute();

        require(outputToken.balanceOf(maker) == 3);
        require(outputToken.balanceOf(solver) == 4997);
        require(inputToken.balanceOf(solver) == 1);
        require(desk.filledAmount(digest) == 1);
        require(desk.accruedFees(address(outputToken)) == 0);
    }

    function testInvalidOrderReverts() external {
        order.outputToken = address(inputToken);
        vm.prank(solver);
        vm.expectRevert(IContract.InvalidOrder.selector);
        desk.requestFill{value: 1 ether}(order, 100, v, r, s);
    }

    function _signOrder() private {
        digest = keccak256(abi.encode(block.chainid, address(desk), order));
        bytes32 ethSigned = keccak256(
            abi.encodePacked("\x19Ethereum Signed Message:\n32", digest)
        );
        (v, r, s) = vm.sign(MAKER_KEY, ethSigned);
    }

    function _request(uint256 amount) private {
        vm.prank(solver);
        desk.requestFill{value: 1 ether}(order, amount, v, r, s);
    }

    function _requestFor(address who, uint256 amount) private {
        vm.prank(who);
        desk.requestFill{value: 1 ether}(order, amount, v, r, s);
    }

    function _execute() private {
        vm.prank(solver);
        desk.executeFill(digest);
    }

    function _hasPending() private view returns (bool) {
        IContract.PendingFill memory p = desk.pendingOf(digest);
        return p.active;
    }
}
