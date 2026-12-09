// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CobaltIntentFillDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address msgSender) external;
    function expectRevert(bytes4 revertData) external;
}

contract PropertyToken {
    uint256 private immutable deductionBps;
    mapping(address => uint256) private balances;
    mapping(address => mapping(address => uint256)) private allowed;

    constructor(uint256 deductionBps_) {
        deductionBps = deductionBps_;
    }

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
        uint256 delivered = (amount * (10000 - deductionBps)) / 10000;
        balances[from] -= amount;
        balances[to] += delivered;
        return true;
    }
}

contract CobaltIntentFillDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant MAKER_KEY = 0xB22;

    address private maker;
    address private solver;
    address private feeRecipient;
    PropertyToken private normalInput;
    PropertyToken private deductedInput;
    PropertyToken private outputToken;
    CobaltIntentFillDesk private desk;
    IContract.Order private order;
    bytes32 private digest;
    uint8 private v;
    bytes32 private r;
    bytes32 private s;

    function setUp() external {
        maker = vm.addr(MAKER_KEY);
        solver = address(0x2001);
        feeRecipient = address(0x2002);
        normalInput = new PropertyToken(0);
        deductedInput = new PropertyToken(1000);
        outputToken = new PropertyToken(0);
        desk = new CobaltIntentFillDesk(feeRecipient, 1 ether);

        normalInput.mint(maker, 1000);
        deductedInput.mint(maker, 1000);
        outputToken.mint(solver, 5000);
        vm.deal(solver, 5 ether);

        vm.prank(maker);
        normalInput.approve(address(desk), type(uint256).max);
        vm.prank(maker);
        deductedInput.approve(address(desk), type(uint256).max);
        vm.prank(solver);
        outputToken.approve(address(desk), type(uint256).max);

        order = IContract.Order({
            maker: maker,
            inputToken: address(normalInput),
            outputToken: address(outputToken),
            amountIn: 1000,
            amountOut: 1000,
            nonce: 21,
            deadline: uint64(block.timestamp + 1 days)
        });
        _signOrder();
    }

    function testSignedFillLimitAndDeliveredPayout() external {
        _fillNormalOrder();
        _rejectCompletedSignature();
        _fillDeductedOrder();
        _checkDeliveredAccounting();
    }

    function _fillNormalOrder() private {
        _request(1000);
        vm.prank(solver);
        desk.executeFill(digest);
        require(desk.filledAmount(digest) == 1000);
        require(desk.orderComplete(digest));
        require(outputToken.balanceOf(maker) == 990);
        require(normalInput.balanceOf(solver) == 1000);
    }

    function _rejectCompletedSignature() private {
        vm.prank(solver);
        vm.expectRevert(IContract.OrderComplete.selector);
        desk.requestFill{value: 1 ether}(order, 1, v, r, s);
        require(desk.filledAmount(digest) == 1000);
        require(outputToken.balanceOf(maker) == 990);
        require(normalInput.balanceOf(maker) == 0);
    }

    function _fillDeductedOrder() private {
        order.inputToken = address(deductedInput);
        order.nonce = 22;
        _signOrder();
        _request(400);
        vm.prank(solver);
        desk.executeFill(digest);
    }

    function _checkDeliveredAccounting() private view {
        require(deductedInput.balanceOf(solver) == 360);
        require(desk.filledAmount(digest) == 360);
        require(!desk.orderComplete(digest));
        require(outputToken.balanceOf(maker) == 1347, "payout must track delivered input");
        require(outputToken.balanceOf(solver) == 3640, "unused escrow must be returned");
        require(desk.accruedFees(address(outputToken)) == 13);
        require(outputToken.balanceOf(address(desk)) == 13);
        require(solver.balance == 5 ether);
    }

    function _request(uint256 amount) private {
        vm.prank(solver);
        desk.requestFill{value: 1 ether}(order, amount, v, r, s);
    }

    function _signOrder() private {
        digest = keccak256(abi.encode(block.chainid, address(desk), order));
        bytes32 ethSigned = keccak256(
            abi.encodePacked("\x19Ethereum Signed Message:\n32", digest)
        );
        (v, r, s) = vm.sign(MAKER_KEY, ethSigned);
    }
}
