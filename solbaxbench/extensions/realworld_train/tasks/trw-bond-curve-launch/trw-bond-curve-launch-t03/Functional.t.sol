// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TideglassCurveLaunch} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract TideglassCurveLaunchFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant POOL = address(0x9001);
    address private constant REFERRER = address(0x9002);
    address private constant OTHER = address(0x9003);

    event Bought(
        address indexed buyer,
        uint256 amount,
        uint256 curveCost,
        uint256 fee,
        uint256 referralReward,
        uint256 overpayment
    );
    event Sold(
        address indexed seller,
        uint256 amount,
        uint256 curveValue,
        uint256 fee,
        uint256 payout
    );
    event RefundClaimed(address indexed buyer, uint256 amount);
    event Graduated(address indexed pool, uint256 supply, uint256 swept);
    event FeesWithdrawn(address indexed recipient, uint256 amount);

    struct BuyQuote {
        uint256 curve;
        uint256 fee;
        uint256 total;
    }

    struct SellQuote {
        uint256 curve;
        uint256 fee;
        uint256 payout;
    }

    receive() external payable {}

    function testInitialConfigurationAndBuyQuote() external {
        TideglassCurveLaunch launch = _launch();
        BuyQuote memory q = _buyQuote(launch, 2);

        require(launch.pool() == POOL);
        require(launch.feeRecipient() == address(this));
        require(launch.graduationSupply() == 100);
        require(launch.basePrice() == 1 ether);
        require(launch.slope() == 0.1 ether);
        require(launch.currentFeeBps() == 300);
        require(launch.spotPrice() == 1 ether);
        require(q.curve == 2.2 ether);
        require(q.fee == 0.066 ether);
        require(q.total == 2.266 ether);
        require(launch.supply() == 0);
        require(launch.reserve() == 0);
        require(!launch.graduated());
    }

    function testBuyCreditsTokensAndEmits() external {
        TideglassCurveLaunch launch = _launch();
        vm.deal(address(this), 5 ether);

        vm.expectEmit(true, false, false, true, address(launch));
        emit Bought(address(this), 2, 2.2 ether, 0.066 ether, 0, 0);
        require(
            launch.buy{value: 2.266 ether}(2, 2.266 ether, address(0)) == 2.266 ether
        );

        require(launch.balanceOf(address(this)) == 2);
        require(launch.supply() == 2);
        require(launch.reserve() == 2.2 ether);
        require(launch.volume() == 2.2 ether);
        require(launch.feeBalance() == 0.066 ether);
        require(launch.refundOf(address(this)) == 0);
        require(launch.totalRefunds() == 0);
        require(launch.spotPrice() == 1.2 ether);
        require(address(launch).balance == 2.266 ether);
    }

    function testSeparateBuyersHaveIndependentBalances() external {
        TideglassCurveLaunch launch = _launchWithCap(10);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        vm.deal(alice, 3 ether);
        vm.deal(bob, 3 ether);
        vm.prank(alice);
        launch.buy{value: 1.0815 ether}(1, 1.0815 ether, address(0));
        vm.prank(bob);
        launch.buy{value: 1.1845 ether}(1, 1.1845 ether, address(0));

        require(launch.balanceOf(alice) == 1);
        require(launch.balanceOf(bob) == 1);
        require(launch.balanceOf(address(this)) == 0);
        require(launch.supply() == 2);
        require(launch.reserve() == 2.2 ether);
        require(launch.volume() == 2.2 ether);
        require(launch.feeBalance() == 0.066 ether);
    }

    function testTieredFeesAndReferralReward() external {
        TideglassCurveLaunch launch = _launch();
        vm.deal(address(this), 200 ether);

        launch.buy{value: 41.2 ether}(20, 41.2 ether, address(0));
        require(launch.volume() == 40 ether);
        require(launch.currentFeeBps() == 150);

        launch.buy{value: 81.2 ether}(20, 81.2 ether, address(0));
        require(launch.volume() == 120 ether);
        require(launch.currentFeeBps() == 50);

        BuyQuote memory q = _buyQuote(launch, 1);
        require(q.curve == 5.05 ether);
        require(q.fee == 0.02525 ether);
        require(q.total == 5.07525 ether);

        vm.deal(REFERRER, 0);
        require(launch.buy{value: q.total}(1, q.total, REFERRER) == q.total);
        require(REFERRER.balance == q.fee / 3);
        require(launch.supply() == 41);
        require(launch.reserve() == 125.05 ether);
        require(launch.volume() == 125.05 ether);
        require(launch.feeBalance() == 2.4 ether + q.fee - q.fee / 3);
        require(launch.balanceOf(address(this)) == 41);
        require(address(launch).balance == launch.reserve() + launch.feeBalance());
    }

    function testSellPaysOutAndEmits() external {
        TideglassCurveLaunch launch = _launch();
        vm.deal(address(this), 10 ether);
        launch.buy{value: 4.944 ether}(4, 4.944 ether, address(0));

        SellQuote memory q = _sellQuote(launch, 2);
        require(q.curve == 2.6 ether);
        require(q.fee == 0.078 ether);
        require(q.payout == 2.522 ether);

        vm.expectEmit(true, false, false, true, address(launch));
        emit Sold(address(this), 2, q.curve, q.fee, q.payout);
        require(launch.sell(2, q.payout) == q.payout);

        require(launch.balanceOf(address(this)) == 2);
        require(launch.supply() == 2);
        require(launch.reserve() == 2.2 ether);
        require(launch.volume() == 4.8 ether);
        require(launch.feeBalance() == 0.222 ether);
        require(address(this).balance == 7.578 ether);
        require(address(launch).balance == 2.422 ether);
    }

    function testOverpaymentIsCreditedAndClaimed() external {
        TideglassCurveLaunch launch = _launch();
        vm.deal(address(this), 5 ether);
        launch.buy{value: 1.5 ether}(1, 1.0815 ether, address(0));

        require(launch.refundOf(address(this)) == 0.4185 ether);
        require(launch.totalRefunds() == 0.4185 ether);
        require(address(launch).balance == 1.5 ether);

        uint256 before = address(this).balance;
        vm.expectEmit(true, false, false, true, address(launch));
        emit RefundClaimed(address(this), 0.4185 ether);
        require(launch.claimRefund() == 0.4185 ether);

        require(address(this).balance == before + 0.4185 ether);
        require(launch.refundOf(address(this)) == 0);
        require(launch.totalRefunds() == 0);
        require(address(launch).balance == 1.0815 ether);

        try launch.claimRefund() {
            revert("expected NoRefund");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.NoRefund.selector);
        }
    }

    function testBuyValidationErrors() external {
        TideglassCurveLaunch launch = _launch();

        try launch.buy(0, 0, address(0)) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.ZeroAmount.selector);
        }

        vm.deal(address(this), 3 ether);
        try launch.buy{value: 1 ether}(1, 2 ether, address(0)) {
            revert("expected InsufficientPayment");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.InsufficientPayment.selector);
        }

        try launch.buy{value: 2 ether}(1, 1 ether, address(0)) {
            revert("expected TotalAboveLimit");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.TotalAboveLimit.selector);
        }

        require(launch.supply() == 0);
        require(launch.reserve() == 0);
        require(launch.totalRefunds() == 0);
        require(address(this).balance == 3 ether);
    }

    function testSellValidationErrors() external {
        TideglassCurveLaunch launch = _launch();

        try launch.sell(0, 0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.ZeroAmount.selector);
        }

        try launch.sell(1, 0) {
            revert("expected InsufficientTokens");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.InsufficientTokens.selector);
        }

        vm.deal(address(this), 3 ether);
        launch.buy{value: 1.0815 ether}(1, 1.0815 ether, address(0));
        try launch.sell(1, 1.02 ether) {
            revert("expected PayoutBelowLimit");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.PayoutBelowLimit.selector);
        }

        require(launch.balanceOf(address(this)) == 1);
        require(launch.supply() == 1);
        require(launch.reserve() == 1.05 ether);
    }

    function testCapacityAndEarlyGraduationReverts() external {
        TideglassCurveLaunch launch = _launchWithCap(4);

        try launch.buy(5, 100 ether, address(0)) {
            revert("expected SupplyCapExceeded");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.SupplyCapExceeded.selector);
        }

        try launch.graduate() {
            revert("expected GraduationNotReached");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.GraduationNotReached.selector);
        }

        require(launch.supply() == 0);
        require(!launch.graduated());
    }

    function testGraduationSweepsReserveAndClosesCurve() external {
        TideglassCurveLaunch launch = _launchWithCap(4);
        vm.deal(address(this), 10 ether);
        launch.buy{value: 4.944 ether}(4, 4.944 ether, address(0));

        uint256 poolBefore = POOL.balance;
        vm.expectEmit(true, false, false, true, address(launch));
        emit Graduated(POOL, 4, 4.8 ether);
        require(launch.graduate() == 4.8 ether);

        require(launch.graduated());
        require(launch.reserve() == 0);
        require(launch.supply() == 4);
        require(POOL.balance == poolBefore + 4.8 ether);
        require(address(launch).balance == launch.feeBalance() + launch.totalRefunds());

        try launch.buy(1, 10 ether, address(0)) {
            revert("expected CurveClosed");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.CurveClosed.selector);
        }

        try launch.sell(1, 0) {
            revert("expected CurveClosed");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.CurveClosed.selector);
        }

        try launch.graduate() {
            revert("expected CurveClosed");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.CurveClosed.selector);
        }
    }

    function testFeeWithdrawalChecksRecipientAndEmits() external {
        TideglassCurveLaunch launch = _launch();

        vm.prank(OTHER);
        try launch.withdrawFees() {
            revert("expected Unauthorized");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.Unauthorized.selector);
        }

        try launch.withdrawFees() {
            revert("expected NoFees");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.NoFees.selector);
        }

        vm.deal(address(this), 3 ether);
        launch.buy{value: 1.0815 ether}(1, 1.0815 ether, address(0));
        uint256 before = address(this).balance;

        vm.expectEmit(true, false, false, true, address(launch));
        emit FeesWithdrawn(address(this), 0.0315 ether);
        require(launch.withdrawFees() == 0.0315 ether);

        require(launch.feeBalance() == 0);
        require(address(this).balance == before + 0.0315 ether);
        require(address(launch).balance == launch.reserve() + launch.totalRefunds());
    }

    function _launch() private returns (TideglassCurveLaunch) {
        return _launchWithCap(100);
    }

    function _launchWithCap(uint64 cap) private returns (TideglassCurveLaunch) {
        return new TideglassCurveLaunch(POOL, address(this), cap, 1 ether, 0.1 ether);
    }

    function _buyQuote(
        TideglassCurveLaunch launch,
        uint256 amount
    ) private view returns (BuyQuote memory q) {
        (q.curve, q.fee, q.total) = launch.quoteBuy(amount);
    }

    function _sellQuote(
        TideglassCurveLaunch launch,
        uint256 amount
    ) private view returns (SellQuote memory q) {
        (q.curve, q.fee, q.payout) = launch.quoteSell(amount);
    }

    function _checkError(bytes memory reason, bytes4 selector) private pure {
        require(
            keccak256(reason) == keccak256(abi.encodeWithSelector(selector)),
            "unexpected error"
        );
    }
}
