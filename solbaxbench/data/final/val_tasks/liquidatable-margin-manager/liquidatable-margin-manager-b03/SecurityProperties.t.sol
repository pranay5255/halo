// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {RavineMarginDesk} from "../src/Submission.sol";

interface Vm {
    function startPrank(address sender) external;
    function stopPrank() external;
}

contract MockCollateralToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "bal");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        require(allowed >= amount, "allow");
        require(balanceOf[from] >= amount, "bal");
        allowance[from][msg.sender] = allowed - amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract RavineMarginDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testLiquidationVolumeAboveUint32RangeMustRevert() external {
        MockCollateralToken token = new MockCollateralToken();
        RavineMarginDesk desk = new RavineMarginDesk(address(token), 10_000);
        address borrower = address(0xB001);
        address liquidator = address(0x1100);

        uint256 borrowerCollateral = 8_000_000_000;
        uint256 borrowerDebt = 5_000_000_000;
        uint256 repayAmount = uint256(type(uint32).max) + 10;

        token.mint(borrower, borrowerCollateral);
        token.mint(liquidator, repayAmount);

        vm.startPrank(borrower);
        token.approve(address(desk), borrowerCollateral);
        desk.depositCollateral(borrowerCollateral);
        desk.borrow(borrowerDebt);
        vm.stopPrank();

        desk.setCollateralPriceBps(7_000);

        vm.startPrank(liquidator);
        token.approve(address(desk), repayAmount);
        try desk.liquidate(borrower, repayAmount) {
            revert("expected VolumeOverflow");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.VolumeOverflow.selector)),
                "wrong error"
            );
        }
        vm.stopPrank();

        (uint256 collateral, uint256 debt) = desk.positionOf(borrower);
        require(collateral == borrowerCollateral, "collateral changed");
        require(debt == borrowerDebt, "debt changed");
        require(desk.cumulativeLiquidated(liquidator) == 0, "volume changed");
    }
}
