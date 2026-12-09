// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CopperBeechFlashMinter} from "../src/Submission.sol";

contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    bool public failTransferFrom;

    constructor(uint256 supply) {
        balanceOf[msg.sender] = supply;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransferFrom) return false;
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function setFailTransferFrom(bool value) external {
        failTransferFrom = value;
    }
}

contract RogueBorrower {
    CopperBeechFlashMinter public desk;
    MockToken public token;

    constructor(address desk_, address token_) {
        desk = CopperBeechFlashMinter(desk_);
        token = MockToken(token_);
    }

    function takeLoan(uint256 amount) external {
        desk.flashLoan(amount, "");
    }

    function onFlashLoan(address, uint256 amount, uint256 fee, bytes calldata) external {
        token.approve(address(desk), amount + fee);
        token.setFailTransferFrom(true);
    }
}

contract CopperBeechFlashMinterPropertiesTest {
    MockToken private token;
    CopperBeechFlashMinter private desk;

    function setUp() external {
        token = new MockToken(1_000_000 ether);
        desk = new CopperBeechFlashMinter(address(token), 1000 ether, 100);
        token.approve(address(desk), type(uint256).max);
        desk.deposit(500 ether);
    }

    function testPoolBalanceCoversAmountPlusFeeAfterCallback() external {
        RogueBorrower rogue = new RogueBorrower(address(desk), address(token));
        token.approve(address(this), type(uint256).max);
        token.transferFrom(address(this), address(rogue), 5 ether);
        uint256 before = desk.available();
        try rogue.takeLoan(100 ether) {
            revert("expected RepaymentFailed");
        }
        catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RepaymentFailed.selector)),
                "wrong revert reason"
            );
        }
        require(
            desk.available() == before,
            "pool balance must still cover the full amount plus fee"
        );
        require(
            desk.available() >= 500 ether,
            "pool must never be left short by a completed callback"
        );
    }
}
