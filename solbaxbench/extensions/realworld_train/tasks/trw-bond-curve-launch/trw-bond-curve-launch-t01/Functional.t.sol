// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SorrelCapCurveLaunch} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract CurveTokenMock {
    mapping(address => uint256) private balances;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function burn(address from, uint256 amount) external {
        require(balances[from] >= amount, "insufficient token balance");
        balances[from] -= amount;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }
}

contract RejectingReceiver {
    receive() external payable {
        revert("native payment rejected");
    }
}

contract SorrelCapCurveLaunchFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant POOL = address(0x9001);
    address private constant REFERRER = address(0x9002);

    struct Fixture {
        SorrelCapCurveLaunch launch;
        CurveTokenMock token;
    }

    event Purchased(
        address indexed buyer,
        uint256 amount,
        uint256 cost,
        uint256 newReserve,
        uint256 newSupply
    );
    event Sold(
        address indexed seller,
        uint256 amount,
        uint256 proceeds,
        uint256 newReserve,
        uint256 newSupply
    );
    event RefundClaimed(address indexed buyer, uint256 amount);
    event Graduated(address indexed pool, uint256 amount, uint256 totalSupply);

    receive() external payable {}

    function testQuoteBuyAndOverpaymentAccounting() external {
        Fixture memory f = _fixture(20 ether, 100 ether);
        require(f.launch.quote(0) == 0);
        require(f.launch.quote(2) == 2.5 ether);

        vm.deal(address(this), 3 ether);
        vm.expectEmit(true, false, false, true, address(f.launch));
        emit Purchased(address(this), 2, 2.5 ether, 2.5 ether, 2);
        f.launch.buy{value: 3 ether}(2);

        require(f.launch.reserve() == 2.5 ether);
        require(f.launch.sold() == 2);
        require(!f.launch.graduated());
        require(f.launch.contributionOf(address(this)) == 2.75 ether);
        require(f.launch.refundOf(address(this)) == 0.25 ether);
        require(f.token.balanceOf(address(this)) == 2);
        require(REFERRER.balance == 0.25 ether);
        require(address(f.launch).balance == 2.75 ether);
    }

    function testIndependentBuyersShareCurveButNotCaps() external {
        Fixture memory f = _fixture(5 ether, 100 ether);
        address other = address(0xBEEF);
        vm.deal(address(this), 1.1 ether);
        vm.deal(other, 1.65 ether);

        f.launch.buy{value: 1.1 ether}(1);
        vm.prank(other);
        f.launch.buy{value: 1.65 ether}(1);

        require(f.launch.sold() == 2);
        require(f.launch.reserve() == 2.5 ether);
        require(f.launch.contributionOf(address(this)) == 1.1 ether);
        require(f.launch.contributionOf(other) == 1.65 ether);
        require(f.token.balanceOf(address(this)) == 1);
        require(f.token.balanceOf(other) == 1);
        require(f.launch.quote(1) == 2 ether);
        require(f.launch.sellQuote(1) == 1.5 ether);
        require(f.launch.sellQuote(2) == 2.5 ether);
    }

    function testSellUsesHighestPricedUnits() external {
        Fixture memory f = _fixture(10 ether, 100 ether);
        vm.deal(address(this), 2.75 ether);
        f.launch.buy{value: 2.75 ether}(2);
        uint256 before = address(this).balance;

        vm.expectEmit(true, false, false, true, address(f.launch));
        emit Sold(address(this), 1, 1.5 ether, 1 ether, 1);
        f.launch.sell(1);

        require(address(this).balance == before + 1.5 ether);
        require(f.launch.reserve() == 1 ether);
        require(f.launch.sold() == 1);
        require(f.launch.contributionOf(address(this)) == 2.75 ether);
        require(f.token.balanceOf(address(this)) == 1);
        require(f.launch.sellQuote(1) == 1 ether);
        require(f.launch.quote(1) == 1.5 ether);
        require(address(f.launch).balance == 1 ether);
    }

    function testRefundClaimAndEmptyClaimRevert() external {
        Fixture memory f = _fixture(5 ether, 100 ether);
        vm.deal(address(this), 2 ether);
        f.launch.buy{value: 2 ether}(1);
        require(f.launch.refundOf(address(this)) == 0.9 ether);
        uint256 before = address(this).balance;

        vm.expectEmit(true, false, false, true, address(f.launch));
        emit RefundClaimed(address(this), 0.9 ether);
        f.launch.claimRefund();

        require(address(this).balance == before + 0.9 ether);
        require(f.launch.refundOf(address(this)) == 0);
        require(address(f.launch).balance == 1 ether);

        try f.launch.claimRefund() {
            revert("expected NothingToRefund");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.NothingToRefund.selector);
        }
        require(f.launch.reserve() == 1 ether);
        require(f.launch.sold() == 1);
    }

    function testGraduationSweepsReserveAndRetainsViews() external {
        Fixture memory f = _fixture(10 ether, 2.5 ether);
        vm.deal(address(this), 5 ether);

        vm.expectEmit(true, false, false, true, address(f.launch));
        emit Purchased(address(this), 2, 2.5 ether, 2.5 ether, 2);
        vm.expectEmit(true, false, false, true, address(f.launch));
        emit Graduated(POOL, 2.5 ether, 2);
        f.launch.buy{value: 2.75 ether}(2);

        require(f.launch.graduated());
        require(f.launch.reserve() == 0);
        require(f.launch.sold() == 2);
        require(POOL.balance == 2.5 ether);
        require(address(f.launch).balance == 0);
        require(f.launch.quote(1) == 2 ether);
        require(f.launch.sellQuote(2) == 2.5 ether);
        require(f.token.balanceOf(address(this)) == 2);
    }

    function testPostGraduationTradingRevertsButRefundClaimsWork() external {
        Fixture memory f = _fixture(5 ether, 1 ether);
        vm.deal(address(this), 5 ether);
        f.launch.buy{value: 2 ether}(1);
        require(f.launch.graduated());
        require(f.launch.refundOf(address(this)) == 0.9 ether);

        try f.launch.buy{value: 2 ether}(1) {
            revert("expected AlreadyGraduated");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.AlreadyGraduated.selector);
        }
        try f.launch.sell(1) {
            revert("expected AlreadyGraduated");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.AlreadyGraduated.selector);
        }

        f.launch.claimRefund();
        require(f.launch.refundOf(address(this)) == 0);
        require(f.launch.reserve() == 0);
        require(f.launch.sold() == 1);
        require(address(f.launch).balance == 0);
    }

    function testPaymentAndLifetimeCapValidation() external {
        Fixture memory f = _fixture(1.1 ether, 100 ether);
        vm.deal(address(this), 10 ether);

        try f.launch.buy{value: 1 ether}(1) {
            revert("expected InsufficientPayment");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.InsufficientPayment.selector);
        }
        require(f.launch.sold() == 0);
        require(f.launch.contributionOf(address(this)) == 0);

        f.launch.buy{value: 1.1 ether}(1);
        try f.launch.buy{value: 1.65 ether}(1) {
            revert("expected CapExceeded");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.CapExceeded.selector);
        }

        require(f.launch.sold() == 1);
        require(f.launch.reserve() == 1 ether);
        require(f.launch.contributionOf(address(this)) == 1.1 ether);
        require(f.token.balanceOf(address(this)) == 1);
    }

    function testZeroAmountAndSupplyValidation() external {
        Fixture memory f = _fixture(5 ether, 100 ether);

        try f.launch.buy{value: 0}(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.ZeroAmount.selector);
        }
        try f.launch.sell(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.ZeroAmount.selector);
        }
        try f.launch.sell(1) {
            revert("expected InsufficientSupply");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.InsufficientSupply.selector);
        }

        require(f.launch.quote(0) == 0);
        require(f.launch.sellQuote(0) == 0);
        require(f.launch.reserve() == 0);
        require(f.launch.sold() == 0);
        require(!f.launch.graduated());
    }

    function testReferrerTransferFailureRollsBackPurchase() external {
        RejectingReceiver referrer = new RejectingReceiver();
        SorrelCapCurveLaunch launch = new SorrelCapCurveLaunch(
            address(new CurveTokenMock()),
            POOL,
            address(referrer),
            10 ether,
            100 ether
        );
        vm.deal(address(this), 2 ether);

        try launch.buy{value: 1.1 ether}(1) {
            revert("expected TransferFailed");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.TransferFailed.selector);
        }

        require(launch.reserve() == 0);
        require(launch.sold() == 0);
        require(launch.contributionOf(address(this)) == 0);
        require(launch.refundOf(address(this)) == 0);
        require(address(launch).balance == 0);
    }

    function _fixture(uint256 cap, uint256 target) private returns (Fixture memory f) {
        f.token = new CurveTokenMock();
        f.launch = new SorrelCapCurveLaunch(address(f.token), POOL, REFERRER, cap, target);
        vm.deal(POOL, 0);
        vm.deal(REFERRER, 0);
    }

    function _checkError(bytes memory reason, bytes4 selector) private pure {
        require(
            keccak256(reason) == keccak256(abi.encodeWithSelector(selector)),
            "unexpected custom error"
        );
    }
}
