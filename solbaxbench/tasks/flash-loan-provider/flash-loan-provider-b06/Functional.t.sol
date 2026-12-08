// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MistBatchFlashDesk} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function prank(address sender) external;
}

contract MockERC20 {
    mapping(address => uint256) public balanceOf;
    bool public failTransfer;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function setFailTransfer(bool value) external {
        failTransfer = value;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfer) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransfer) return false;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract MockTokenPriceFeed {
    int256 public answer;
    uint256 public updatedAt;

    constructor(int256 answer_, uint256 updatedAt_) {
        answer = answer_;
        updatedAt = updatedAt_;
    }

    function set(int256 answer_, uint256 updatedAt_) external {
        answer = answer_;
        updatedAt = updatedAt_;
    }

    function latestRoundData()
        external
        view
        returns (
            uint80,
            int256,
            uint256,
            uint256,
            uint80
        )
    {
        return (1, answer, updatedAt, updatedAt, 1);
    }
}

contract GoodBatchBorrower {
    MockERC20 private immutable token;

    constructor(address token_) {
        token = MockERC20(token_);
    }

    function onBatchFlashLoan(
        address,
        address,
        uint256[] calldata amounts,
        uint256[] calldata fees,
        bytes calldata
    ) external returns (bytes32) {
        uint256 totalAmount;
        uint256 totalFee;
        for (uint256 i = 0; i < amounts.length; i++) {
            totalAmount += amounts[i];
            totalFee += fees[i];
        }
        require(token.transfer(msg.sender, totalAmount + totalFee));
        return keccak256("IFlashBatchBorrower.onBatchFlashLoan");
    }
}

contract BadCallbackBorrower {
    function onBatchFlashLoan(
        address,
        address,
        uint256[] calldata,
        uint256[] calldata,
        bytes calldata
    ) external pure returns (bytes32) {
        return bytes32(uint256(123));
    }
}

contract ShortRepayBorrower {
    MockERC20 private immutable token;

    constructor(address token_) {
        token = MockERC20(token_);
    }

    function onBatchFlashLoan(
        address,
        address,
        uint256[] calldata amounts,
        uint256[] calldata,
        bytes calldata
    ) external returns (bytes32) {
        uint256 totalAmount;
        for (uint256 i = 0; i < amounts.length; i++) {
            totalAmount += amounts[i];
        }
        require(token.transfer(msg.sender, totalAmount));
        return keccak256("IFlashBatchBorrower.onBatchFlashLoan");
    }
}

contract MistBatchFlashDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event FlashLoanEntry(address indexed receiver, uint256 indexed entry, uint256 amount, uint256 fee);
    event FlashBatchExecuted(address indexed initiator, address indexed receiver, uint256 totalAmount, uint256 totalFee);

    function _deploy() internal returns (MistBatchFlashDesk desk, MockERC20 token, MockTokenPriceFeed feed) {
        token = new MockERC20();
        feed = new MockTokenPriceFeed(2e8, block.timestamp);
        desk = new MistBatchFlashDesk(address(token), address(feed));
        token.mint(address(desk), 1_000_000 ether);
    }

    function _amounts2(uint256 a, uint256 b) internal pure returns (uint256[] memory arr) {
        arr = new uint256[](2);
        arr[0] = a;
        arr[1] = b;
    }

    function _amounts3(uint256 a, uint256 b, uint256 c) internal pure returns (uint256[] memory arr) {
        arr = new uint256[](3);
        arr[0] = a;
        arr[1] = b;
        arr[2] = c;
    }

    function testQuoteBatchComputesFloorFeesAndTotals() external {
        (MistBatchFlashDesk desk, , ) = _deploy();
        uint256[] memory amounts = _amounts3(1000 ether, 4000 ether, 10_000 ether);
        (uint256[] memory fees, uint256 totalAmount, uint256 totalFee) = desk.quoteBatch(amounts);

        require(fees.length == 3, "fees length");
        require(fees[0] == 2.5 ether, "fee0");
        require(fees[1] == 3.6 ether, "fee1");
        require(fees[2] == 9 ether, "fee2");
        require(totalAmount == 15_000 ether, "totalAmount");
        require(totalFee == 15.1 ether, "totalFee");
    }

    function testFlashBatchExecutesAndEmitsEntryAndBatchEvents() external {
        (MistBatchFlashDesk desk, MockERC20 token, ) = _deploy();
        GoodBatchBorrower borrower = new GoodBatchBorrower(address(token));
        uint256[] memory amounts = _amounts2(1000 ether, 4000 ether);
        token.mint(address(borrower), 6.1 ether);

        vm.expectEmit(true, true, false, true, address(desk));
        emit FlashLoanEntry(address(borrower), 0, 1000 ether, 2.5 ether);
        vm.expectEmit(true, true, false, true, address(desk));
        emit FlashLoanEntry(address(borrower), 1, 4000 ether, 3.6 ether);
        vm.expectEmit(true, true, false, true, address(desk));
        emit FlashBatchExecuted(address(this), address(borrower), 5000 ether, 6.1 ether);

        uint256 beforeBalance = token.balanceOf(address(desk));
        desk.flashBatch(address(borrower), amounts, bytes("ok"));
        uint256 afterBalance = token.balanceOf(address(desk));

        require(afterBalance == beforeBalance + 6.1 ether, "fee not collected");
        require(token.balanceOf(address(borrower)) == 0, "borrower leftover");
    }

    function testFlashBatchSupportsDifferentInitiator() external {
        (MistBatchFlashDesk desk, MockERC20 token, ) = _deploy();
        GoodBatchBorrower borrower = new GoodBatchBorrower(address(token));
        uint256[] memory amounts = _amounts2(1000 ether, 1000 ether);
        token.mint(address(borrower), 5 ether);
        address initiator = address(0xBEEF);

        vm.expectEmit(true, true, false, true, address(desk));
        emit FlashBatchExecuted(initiator, address(borrower), 2000 ether, 5 ether);

        vm.prank(initiator);
        desk.flashBatch(address(borrower), amounts, bytes("actor"));
    }

    function testQuoteBatchEmptyReverts() external {
        (MistBatchFlashDesk desk, , ) = _deploy();
        uint256[] memory amounts = new uint256[](0);

        try desk.quoteBatch(amounts) {
            revert("expected ZeroEntries");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroEntries.selector)),
                "wrong error"
            );
        }
    }

    function testQuoteBatchZeroEntryReverts() external {
        (MistBatchFlashDesk desk, , ) = _deploy();
        uint256[] memory amounts = _amounts2(1 ether, 0);

        try desk.quoteBatch(amounts) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)),
                "wrong error"
            );
        }
    }

    function testFlashBatchZeroReceiverReverts() external {
        (MistBatchFlashDesk desk, , ) = _deploy();
        uint256[] memory amounts = _amounts2(1 ether, 2 ether);

        try desk.flashBatch(address(0), amounts, bytes("x")) {
            revert("expected InvalidReceiver");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidReceiver.selector)),
                "wrong error"
            );
        }
    }

    function testFlashBatchInvalidCallbackReverts() external {
        (MistBatchFlashDesk desk, , ) = _deploy();
        BadCallbackBorrower borrower = new BadCallbackBorrower();
        uint256[] memory amounts = _amounts2(1000 ether, 1000 ether);

        try desk.flashBatch(address(borrower), amounts, bytes("bad")) {
            revert("expected InvalidCallback");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidCallback.selector)),
                "wrong error"
            );
        }
    }

    function testFlashBatchRepaymentShortfallReverts() external {
        (MistBatchFlashDesk desk, MockERC20 token, ) = _deploy();
        ShortRepayBorrower borrower = new ShortRepayBorrower(address(token));
        uint256[] memory amounts = _amounts2(1000 ether, 4000 ether);

        try desk.flashBatch(address(borrower), amounts, bytes("short")) {
            revert("expected RepaymentShortfall");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RepaymentShortfall.selector)),
                "wrong error"
            );
        }
    }

    function testQuoteBatchInvalidPriceReverts() external {
        (MistBatchFlashDesk desk, , MockTokenPriceFeed feed) = _deploy();
        uint256[] memory amounts = _amounts2(1 ether, 2 ether);
        feed.set(0, block.timestamp);

        try desk.quoteBatch(amounts) {
            revert("expected InvalidPrice");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidPrice.selector)),
                "wrong error"
            );
        }
    }

    function testFlashBatchTransferFailureReverts() external {
        (MistBatchFlashDesk desk, MockERC20 token, ) = _deploy();
        GoodBatchBorrower borrower = new GoodBatchBorrower(address(token));
        uint256[] memory amounts = _amounts2(1000 ether, 1000 ether);
        token.setFailTransfer(true);

        try desk.flashBatch(address(borrower), amounts, bytes("fail")) {
            revert("expected TransferFailed");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)),
                "wrong error"
            );
        }
    }
}
