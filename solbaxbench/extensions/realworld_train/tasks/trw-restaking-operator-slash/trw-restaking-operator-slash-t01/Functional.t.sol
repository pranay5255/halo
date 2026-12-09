// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HarrowRestakePool} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract RejectingDelegator {
    function delegate(HarrowRestakePool pool) external payable returns (uint256) {
        return pool.delegateStake{value: msg.value}();
    }

    function withdraw(HarrowRestakePool pool, uint256 shareAmount) external {
        pool.withdraw(shareAmount);
    }

    receive() external payable {
        revert("native payment rejected");
    }
}

contract HarrowRestakePoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OPERATOR = address(0x0FE12);
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);

    event Delegated(address indexed account, uint256 assets, uint256 shares);
    event Withdrawn(address indexed account, uint256 shares, uint256 assets);
    event Slashed(address indexed caller, uint256 assets, uint256 remainingStake);

    function _deploy() private returns (HarrowRestakePool) {
        return new HarrowRestakePool(OPERATOR);
    }

    function _delegate(HarrowRestakePool pool, address account, uint256 amount) private returns (uint256) {
        vm.deal(account, amount);
        vm.prank(account);
        return pool.delegateStake{value: amount}();
    }

    function _withdraw(HarrowRestakePool pool, address account, uint256 shareAmount) private returns (uint256) {
        vm.prank(account);
        return pool.withdraw(shareAmount);
    }

    function _donate(HarrowRestakePool pool, uint256 amount) private {
        vm.deal(address(this), amount);
        (bool ok, ) = address(pool).call{value: amount}("");
        require(ok, "direct transfer failed");
    }

    receive() external payable {}

    function testFirstDelegationMintsSharesAndTracksAccounting() external {
        HarrowRestakePool pool = _deploy();
        uint256 quoted = pool.convertToShares(40 ether);
        require(quoted > 0);
        require(pool.operatorAddress() == OPERATOR);
        require(pool.accountCap() == 100 ether);

        vm.deal(ALICE, 100 ether);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Delegated(ALICE, 40 ether, quoted);
        vm.prank(ALICE);
        uint256 minted = pool.delegateStake{value: 40 ether}();

        require(minted == quoted);
        require(pool.balanceOf(ALICE) == minted);
        require(pool.totalShares() == minted);
        require(pool.totalStaked() == 40 ether);
        require(pool.contributionOf(ALICE) == 40 ether);
        require(ALICE.balance == 60 ether);
    }

    function testSoleDelegatorWithdrawsFullDelegation() external {
        HarrowRestakePool pool = _deploy();
        uint256 shares = _delegate(pool, ALICE, 10 ether);

        vm.expectEmit(true, false, false, true, address(pool));
        emit Withdrawn(ALICE, shares, 10 ether);
        vm.prank(ALICE);
        uint256 paid = pool.withdraw(shares);

        require(paid == 10 ether);
        require(ALICE.balance == 10 ether);
        require(pool.balanceOf(ALICE) == 0);
        require(pool.totalShares() == 0);
        require(pool.totalStaked() == 0);
        require(pool.contributionOf(ALICE) == 10 ether);
    }

    function testTwoDelegatorsShareSlashProRata() external {
        HarrowRestakePool pool = _deploy();
        uint256 aliceShares = _delegate(pool, ALICE, 60 ether);
        uint256 bobShares = _delegate(pool, BOB, 40 ether);

        vm.expectEmit(true, false, false, true, address(pool));
        emit Slashed(OPERATOR, 20 ether, 80 ether);
        vm.prank(OPERATOR);
        pool.slash(20 ether);

        require(OPERATOR.balance == 20 ether);
        require(pool.totalStaked() == 80 ether);
        require(pool.totalShares() == aliceShares + bobShares);
        require(pool.balanceOf(ALICE) == aliceShares);
        require(pool.balanceOf(BOB) == bobShares);
        require(_withdraw(pool, ALICE, aliceShares) == 48 ether);
        require(_withdraw(pool, BOB, bobShares) == 32 ether);
        require(pool.totalShares() == 0);
        require(pool.totalStaked() == 0);
    }

    function testDelegationCapSurvivesWithdrawal() external {
        HarrowRestakePool pool = _deploy();
        uint256 shares = _delegate(pool, ALICE, 60 ether);
        require(_withdraw(pool, ALICE, shares) == 60 ether);
        _delegate(pool, ALICE, 40 ether);
        require(pool.contributionOf(ALICE) == 100 ether);

        vm.deal(ALICE, 1);
        vm.prank(ALICE);
        try pool.delegateStake{value: 1}() {
            revert("expected CapExceeded");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector, 100 ether)));
        }
        require(pool.contributionOf(ALICE) == 100 ether);
        require(pool.totalStaked() == 40 ether);
    }

    function testZeroAndEmptyPoolBoundaries() external {
        HarrowRestakePool pool = _deploy();
        require(pool.convertToShares(1) > 0);

        vm.prank(ALICE);
        try pool.delegateStake{value: 0}() {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }

        vm.prank(ALICE);
        try pool.withdraw(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }

        vm.prank(OPERATOR);
        try pool.slash(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testOnlyOperatorAndSlashLimit() external {
        HarrowRestakePool pool = _deploy();
        _delegate(pool, ALICE, 10 ether);

        vm.prank(BOB);
        try pool.slash(1) {
            revert("expected OnlyOperator");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.OnlyOperator.selector)));
        }

        vm.prank(OPERATOR);
        try pool.slash(10 ether + 1) {
            revert("expected SlashExceedsStake");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.SlashExceedsStake.selector)));
        }
        require(pool.totalStaked() == 10 ether);
    }

    function testWithdrawAboveBalanceReverts() external {
        HarrowRestakePool pool = _deploy();
        uint256 shares = _delegate(pool, ALICE, 1 ether);

        vm.prank(ALICE);
        try pool.withdraw(shares + 1) {
            revert("expected InsufficientShares");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)));
        }
        require(pool.balanceOf(ALICE) == shares);
        require(pool.totalStaked() == 1 ether);
    }

    function testDirectTransferRaisesStakeWithoutMintingShares() external {
        HarrowRestakePool pool = _deploy();
        uint256 shares = _delegate(pool, ALICE, 5 ether);
        _donate(pool, 2 ether);

        require(pool.totalStaked() == 7 ether);
        require(pool.totalShares() == shares);
        require(pool.balanceOf(ALICE) == shares);
        require(pool.contributionOf(ALICE) == 5 ether);
        require(pool.convertToShares(1 ether) > 0);
    }

    function testNativePaymentFailureReverts() external {
        HarrowRestakePool pool = _deploy();
        RejectingDelegator helper = new RejectingDelegator();
        vm.deal(address(helper), 1 ether);
        uint256 shares = helper.delegate{value: 1 ether}(pool);

        try helper.withdraw(pool, shares) {
            revert("expected TransferFailed");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)));
        }
        require(pool.balanceOf(address(helper)) == shares);
        require(pool.totalStaked() == 1 ether);
    }

    function testZeroAddressOperatorReverts() external {
        try new HarrowRestakePool(address(0)) {
            revert("expected ZeroAddress");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
    }
}
