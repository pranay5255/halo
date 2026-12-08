// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SedgeVersionedConverter} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 selector) external;
}

contract ConversionTestToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    bool public failTransfers;

    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }
    function setFailTransfers(bool value) external { failTransfers = value; }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract ConversionTestFeed {
    uint256 public price;
    function setPrice(uint256 value) external { price = value; }
}

contract SedgeVersionedConverterFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event VersionSelected(uint256 version);
    event Converted(address indexed caller, uint256 version, uint256 inputAmount, uint256 outputAmount, uint256 count);

    function deploy() private returns (SedgeVersionedConverter c, ConversionTestToken a, ConversionTestToken b, ConversionTestFeed f) {
        a = new ConversionTestToken();
        b = new ConversionTestToken();
        f = new ConversionTestFeed();
        f.setPrice(2e18);
        c = new SedgeVersionedConverter(address(a), address(b), address(f));
        b.mint(address(c), 10000);
    }

    function testInitialState() external {
        (SedgeVersionedConverter c, ConversionTestToken a, ConversionTestToken b, ConversionTestFeed f) = deploy();
        require(c.admin() == address(this));
        require(c.inputToken() == address(a) && c.outputToken() == address(b));
        require(c.feed() == address(f));
        require(c.version() == 1 && c.conversionCount() == 0);
    }

    function testFirstConversionAndEvent() external {
        (SedgeVersionedConverter c, ConversionTestToken a, ConversionTestToken b,) = deploy();
        a.mint(address(this), 100);
        a.approve(address(c), 100);
        vm.expectEmit(true, false, false, true, address(c));
        emit Converted(address(this), 1, 100, 200, 1);
        require(c.convert(100) == 200);
        require(a.balanceOf(address(c)) == 100 && b.balanceOf(address(this)) == 200);
        require(c.conversionCount() == 1);
    }

    function testVersionsPreserveCountAcrossActors() external {
        (SedgeVersionedConverter c, ConversionTestToken a, ConversionTestToken b,) = deploy();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        a.mint(alice, 100);
        a.mint(bob, 101);
        vm.prank(alice);
        a.approve(address(c), 100);
        vm.prank(alice);
        require(c.convert(100) == 200);
        vm.expectEmit(false, false, false, true, address(c));
        emit VersionSelected(2);
        c.setVersion(2);
        vm.prank(bob);
        a.approve(address(c), 101);
        vm.prank(bob);
        require(c.convert(101) == 200);
        require(b.balanceOf(alice) == 200 && b.balanceOf(bob) == 200);
        require(c.conversionCount() == 2 && c.version() == 2);
        c.setVersion(1);
        require(c.conversionCount() == 2);
    }

    function testPriceChangesAndRounding() external {
        (SedgeVersionedConverter c, ConversionTestToken a, ConversionTestToken b, ConversionTestFeed f) = deploy();
        f.setPrice(15e17);
        a.mint(address(this), 3);
        a.approve(address(c), 3);
        require(c.convert(3) == 4);
        require(b.balanceOf(address(this)) == 4);
    }

    function testInvalidConfiguration() external {
        ConversionTestToken a = new ConversionTestToken();
        ConversionTestFeed f = new ConversionTestFeed();
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new SedgeVersionedConverter(address(a), address(a), address(f));
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new SedgeVersionedConverter(address(0), address(a), address(f));
    }

    function testInvalidVersion() external {
        (SedgeVersionedConverter c,,,) = deploy();
        vm.expectRevert(IContract.InvalidVersion.selector);
        c.setVersion(3);
        require(c.version() == 1);
    }

    function testZeroAmountAndPrice() external {
        (SedgeVersionedConverter c,,, ConversionTestFeed f) = deploy();
        vm.expectRevert(IContract.ZeroAmount.selector);
        c.convert(0);
        f.setPrice(0);
        vm.expectRevert(IContract.InvalidPrice.selector);
        c.convert(1);
        require(c.conversionCount() == 0);
    }

    function testZeroOutput() external {
        (SedgeVersionedConverter c,,, ConversionTestFeed f) = deploy();
        f.setPrice(1);
        vm.expectRevert(IContract.ZeroOutput.selector);
        c.convert(1);
        require(c.conversionCount() == 0);
    }

    function testTransferErrorsRollBack() external {
        (SedgeVersionedConverter c, ConversionTestToken a, ConversionTestToken b,) = deploy();
        a.mint(address(this), 10);
        a.approve(address(c), 10);
        a.setFailTransfers(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        c.convert(10);
        a.setFailTransfers(false);
        b.setFailTransfers(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        c.convert(10);
        require(a.balanceOf(address(this)) == 10 && a.balanceOf(address(c)) == 0);
        require(a.allowance(address(this), address(c)) == 10 && c.conversionCount() == 0);
    }
}
