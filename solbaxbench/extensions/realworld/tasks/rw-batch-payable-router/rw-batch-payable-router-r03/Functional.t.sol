// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {QuillBatchRouter} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function deal(address account, uint256 newBalance) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockERC20 {
    mapping(address => uint256) public balanceOf;
    bool public failTransfers;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function setFailTransfers(bool v) external {
        failTransfers = v;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract QuillBatchRouterFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event OrderFilled(uint256 indexed index, address indexed recipient, uint256 price);
    event FeeCollected(address indexed payer, uint256 requested, uint256 collected);
    event BatchFilled(address indexed payer, uint256 orderCount, uint256 totalValue, uint256 feeCollected, uint8 tier);

    function _orders(address a, address b, address c) private pure returns (IContract.Order[] memory o) {
        o = new IContract.Order[](3);
        o[0] = IContract.Order(payable(a), 1 ether);
        o[1] = IContract.Order(payable(b), 2 ether);
        o[2] = IContract.Order(payable(c), 3 ether);
    }

    function testExecuteBatchPaysEveryRecipient() external {
        MockERC20 token = new MockERC20();
        QuillBatchRouter router = new QuillBatchRouter(address(token));
        address alice = address(0xA11CE0);
        address bob = address(0xB0B0);
        address carol = address(0xCA401);
        address payer = address(0x9A7E10);
        token.mint(payer, 10 ether);
        vm.deal(payer, 10 ether);
        IContract.Order[] memory orders = _orders(alice, bob, carol);
        vm.prank(payer);
        vm.expectEmit(true, true, false, true, address(router));
        emit OrderFilled(0, alice, 1 ether);
        router.executeBatch{value: 6 ether}(orders);
        require(alice.balance == 1 ether);
        require(bob.balance == 2 ether);
        require(carol.balance == 3 ether);
    }

    function testBatchFilledEventCarriesTierAndFee() external {
        MockERC20 token = new MockERC20();
        QuillBatchRouter router = new QuillBatchRouter(address(token));
        address payer = address(0x9A7E10);
        address sink = address(0x51A11);
        token.mint(payer, 10 ether);
        vm.deal(payer, 10 ether);
        IContract.Order[] memory orders = new IContract.Order[](1);
        orders[0] = IContract.Order(payable(sink), 2 ether);
        vm.prank(payer);
        vm.expectEmit(true, false, false, true, address(router));
        emit BatchFilled(payer, 1, 2 ether, 2 ether * 75 / 10_000, 1);
        router.executeBatch{value: 2 ether}(orders);
        require(router.feeCollectedTotal() == 2 ether * 75 / 10_000);
    }

    function testFeeCollectedEventEmitted() external {
        MockERC20 token = new MockERC20();
        QuillBatchRouter router = new QuillBatchRouter(address(token));
        address payer = address(0x9A7E10);
        address sink = address(0x51A11);
        token.mint(payer, 10 ether);
        vm.deal(payer, 10 ether);
        IContract.Order[] memory orders = new IContract.Order[](1);
        orders[0] = IContract.Order(payable(sink), 0.5 ether);
        vm.prank(payer);
        vm.expectEmit(true, false, false, true, address(router));
        emit FeeCollected(payer, 0.5 ether * 25 / 10_000, 0.5 ether * 25 / 10_000);
        router.executeBatch{value: 0.5 ether}(orders);
        require(token.balanceOf(address(router)) == 0.5 ether * 25 / 10_000);
    }

    function testTierScheduleBoundaries() external {
        MockERC20 token = new MockERC20();
        QuillBatchRouter router = new QuillBatchRouter(address(token));
        (uint8 t0, uint256 b0) = router.tierBps(0.5 ether);
        (uint8 t1, uint256 b1) = router.tierBps(1 ether);
        (uint8 t2, uint256 b2) = router.tierBps(9.999 ether);
        (uint8 t3, uint256 b3) = router.tierBps(10 ether);
        (uint8 t4, uint256 b4) = router.tierBps(50 ether);
        require(t0 == 0 && b0 == 25);
        require(t1 == 1 && b1 == 75);
        require(t2 == 1 && b2 == 75);
        require(t3 == 2 && b3 == 150);
        require(t4 == 2 && b4 == 150);
    }

    function testMultiplePayersAccumulateFeesIndependently() external {
        MockERC20 token = new MockERC20();
        QuillBatchRouter router = new QuillBatchRouter(address(token));
        address payerA = address(0xAAAA);
        address payerB = address(0xBBBB);
        address sink = address(0x51A11);
        token.mint(payerA, 10 ether);
        token.mint(payerB, 10 ether);
        vm.deal(payerA, 5 ether);
        vm.deal(payerB, 5 ether);
        IContract.Order[] memory orders = new IContract.Order[](1);
        orders[0] = IContract.Order(payable(sink), 0.5 ether);
        vm.prank(payerA);
        router.executeBatch{value: 0.5 ether}(orders);
        vm.prank(payerB);
        router.executeBatch{value: 0.5 ether}(orders);
        require(router.feeCollectedTotal() == 2 * (0.5 ether * 25 / 10_000));
        require(sink.balance == 1 ether);
    }

    function testZeroOrdersReverts() external {
        MockERC20 token = new MockERC20();
        QuillBatchRouter router = new QuillBatchRouter(address(token));
        IContract.Order[] memory orders = new IContract.Order[](0);
        try router.executeBatch{value: 1 ether}(orders) { revert("expected ZeroOrders"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroOrders.selector)));
        }
    }

    function testZeroPriceReverts() external {
        MockERC20 token = new MockERC20();
        QuillBatchRouter router = new QuillBatchRouter(address(token));
        address payer = address(0x9A7E10);
        vm.deal(payer, 5 ether);
        IContract.Order[] memory orders = new IContract.Order[](2);
        orders[0] = IContract.Order(payable(address(0x51A11)), 1 ether);
        orders[1] = IContract.Order(payable(address(0x52A11)), 0);
        vm.prank(payer);
        try router.executeBatch{value: 2 ether}(orders) { revert("expected ZeroPrice"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroPrice.selector)));
        }
    }

    function testUnderfundedBatchReverts() external {
        MockERC20 token = new MockERC20();
        QuillBatchRouter router = new QuillBatchRouter(address(token));
        address payer = address(0x9A7E10);
        token.mint(payer, 10 ether);
        vm.deal(payer, 0.5 ether);
        IContract.Order[] memory orders = _orders(address(0xA11CE0), address(0xB0B0), address(0xCA401));
        vm.prank(payer);
        try router.executeBatch{value: 0.5 ether}(orders) { revert("expected UnderfundedBatch"); }
        catch (bytes memory reason) {
            require(bytes4(reason) == IContract.UnderfundedBatch.selector);
        }
    }

    function testFeeTransferFailureReverts() external {
        MockERC20 token = new MockERC20();
        QuillBatchRouter router = new QuillBatchRouter(address(token));
        address payer = address(0x9A7E10);
        token.mint(payer, 10 ether);
        token.setFailTransfers(true);
        vm.deal(payer, 5 ether);
        IContract.Order[] memory orders = new IContract.Order[](1);
        orders[0] = IContract.Order(payable(address(0x51A11)), 1 ether);
        vm.prank(payer);
        try router.executeBatch{value: 1 ether}(orders) { revert("expected FeeTransferFailed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.FeeTransferFailed.selector)));
        }
    }
}
