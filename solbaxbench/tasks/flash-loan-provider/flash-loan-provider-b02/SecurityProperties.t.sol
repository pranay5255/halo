// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PinecrestFlashDesk} from "../src/Submission.sol";

interface Vm {
    function expectRevert(bytes4 selector) external;
}

contract FalseRepaymentToken {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address, address, uint256) external pure returns (bool) {
        return false;
    }
}

contract RepaymentBorrower {
    PinecrestFlashDesk private immutable desk;

    constructor(PinecrestFlashDesk desk_) {
        desk = desk_;
    }

    function requestLoan(uint256 amount) external {
        desk.request(amount);
    }

    function executeLoan() external {
        desk.execute();
    }

    function onFlashLoan(address, uint256, uint256) external view {
        require(msg.sender == address(desk));
    }
}

contract PinecrestFlashDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testFalseRepaymentRestoresRequestAndLiquidity() external {
        FalseRepaymentToken asset = new FalseRepaymentToken();
        PinecrestFlashDesk desk = new PinecrestFlashDesk(address(asset));
        RepaymentBorrower borrower = new RepaymentBorrower(desk);
        asset.mint(address(desk), 1000);
        borrower.requestLoan(100);
        vm.expectRevert(IContract.TokenFailure.selector);
        borrower.executeLoan();
        require(desk.pending(address(borrower)) == 100);
        require(asset.balanceOf(address(desk)) == 1000);
        require(asset.balanceOf(address(borrower)) == 0);
    }
}
