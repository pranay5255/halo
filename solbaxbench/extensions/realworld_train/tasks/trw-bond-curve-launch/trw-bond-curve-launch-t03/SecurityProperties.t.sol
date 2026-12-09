// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TideglassCurveLaunch} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract ReferralHelper {
    TideglassCurveLaunch private immutable _launch;
    uint256 private _supplySeen;
    uint256 private _reserveSeen;
    uint256 private _nestedTotal;
    bool private _busy;
    bool private _entered;

    constructor(address launch_) {
        _launch = TideglassCurveLaunch(launch_);
    }

    function supplySeen() external view returns (uint256) {
        return _supplySeen;
    }

    function reserveSeen() external view returns (uint256) {
        return _reserveSeen;
    }

    function nestedTotal() external view returns (uint256) {
        return _nestedTotal;
    }

    function entered() external view returns (bool) {
        return _entered;
    }

    receive() external payable {
        if (_busy) return;
        _busy = true;
        _supplySeen = _launch.supply();
        _reserveSeen = _launch.reserve();
        uint256 total = _quoteOne();
        _nestedTotal = total;
        _launch.buy{value: total}(1, total, address(0));
        _entered = true;
    }

    function _quoteOne() private view returns (uint256 total) {
        (, , total) = _launch.quoteBuy(1);
    }
}

contract TideglassCurveLaunchPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant POOL = address(0x9100);
    address private constant BUYER = address(0x9101);

    receive() external payable {}

    function testReferralCallbackUsesCommittedCurve() external {
        TideglassCurveLaunch launch = _launchWithCap(3);
        ReferralHelper helper = new ReferralHelper(address(launch));

        vm.deal(BUYER, 5 ether);
        vm.deal(address(helper), 5 ether);
        vm.prank(BUYER);
        require(
            launch.buy{value: 2.266 ether}(2, 2.266 ether, address(helper)) == 2.266 ether
        );

        require(helper.entered(), "nested buy must complete");
        require(helper.supplySeen() == 2, "callback must see committed supply");
        require(helper.reserveSeen() == 2.2 ether, "callback must see committed reserve");
        require(helper.nestedTotal() == 1.2875 ether, "nested buy must use current curve");
        require(launch.supply() == 3);
        require(launch.reserve() == 3.45 ether);
        require(launch.volume() == 3.45 ether);
        require(launch.balanceOf(BUYER) == 2);
        require(launch.balanceOf(address(helper)) == 1);
        require(
            address(launch).balance ==
                launch.reserve() + launch.feeBalance() + launch.totalRefunds(),
            "native balance must cover all ledgers"
        );

        require(launch.graduate() == 3.45 ether);
        require(launch.graduated());
        require(launch.reserve() == 0);
        try launch.buy(1, 2 ether, address(0)) {
            revert("expected CurveClosed");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.CurveClosed.selector);
        }
    }

    function testSeparateTinyBuysPreserveCurveReserve() external {
        TideglassCurveLaunch whole = _tinyLaunch();
        TideglassCurveLaunch split = _tinyLaunch();
        vm.deal(address(this), 1 ether);

        _buyExact(whole, 2);
        _buyExact(split, 1);
        _buyExact(split, 1);

        require(whole.supply() == 2);
        require(split.supply() == 2);
        require(
            split.reserve() >= whole.reserve(),
            "separate purchases must not reduce curve reserve"
        );
        require(whole.reserve() == 4);
        require(split.reserve() == 5);
        require(whole.volume() == 4);
        require(split.volume() == 5);
        require(whole.feeBalance() == 1);
        require(split.feeBalance() == 2);
        require(whole.spotPrice() > whole.basePrice(), "spot price must rise with supply");
        require(split.spotPrice() == whole.spotPrice());
        require(address(whole).balance == whole.reserve() + whole.feeBalance());
        require(address(split).balance == split.reserve() + split.feeBalance());
    }

    function _launchWithCap(uint64 cap) private returns (TideglassCurveLaunch) {
        return new TideglassCurveLaunch(POOL, address(this), cap, 1 ether, 0.1 ether);
    }

    function _tinyLaunch() private returns (TideglassCurveLaunch) {
        return new TideglassCurveLaunch(POOL, address(this), 8, 1, 1);
    }

    function _buyExact(TideglassCurveLaunch launch, uint256 amount) private {
        uint256 total = _quoteTotal(launch, amount);
        launch.buy{value: total}(amount, total, address(0));
    }

    function _quoteTotal(
        TideglassCurveLaunch launch,
        uint256 amount
    ) private view returns (uint256 total) {
        (, , total) = launch.quoteBuy(amount);
    }

    function _checkError(bytes memory reason, bytes4 selector) private pure {
        require(
            keccak256(reason) == keccak256(abi.encodeWithSelector(selector)),
            "unexpected error"
        );
    }
}
