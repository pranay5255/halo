// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HarrowRestakePool} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract HarrowRestakePoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OPERATOR = address(0x0FE12);
    address private constant FIRST = address(0xF1257);
    address private constant SECOND = address(0x5EC0D);

    function _donate(HarrowRestakePool pool, uint256 amount) private {
        vm.deal(address(this), amount);
        (bool ok, ) = address(pool).call{value: amount}("");
        require(ok, "direct transfer failed");
    }

    receive() external payable {}

    function testDirectTransferCannotReduceLaterDelegatorBelowTolerance() external {
        HarrowRestakePool pool = new HarrowRestakePool(OPERATOR);

        vm.deal(FIRST, 1);
        vm.prank(FIRST);
        pool.delegateStake{value: 1}();
        _donate(pool, 10000);

        vm.deal(SECOND, 20000);
        vm.prank(SECOND);
        uint256 minted = pool.delegateStake{value: 20000}();
        require(minted > 0, "later delegator received zero shares");

        uint256 bound = minted * pool.totalStaked() / pool.totalShares();
        vm.prank(SECOND);
        require(pool.withdraw(minted) <= bound, "withdrawal exceeded current share value");
        require(SECOND.balance >= 19800, "later delegator lost too much value");
    }
}
